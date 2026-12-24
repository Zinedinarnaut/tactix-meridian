//! Each owner has a separate in-memory channel. No transcript, free-form
//! content, replay, bearer, account identifier or browser commands on this wire.
use crate::Rate;
use axum::extract::ws::{Message, WebSocket};
use serde::{Deserialize, Serialize};
use std::time::Duration;
use tokio::{sync::broadcast, time::timeout};
use uuid::Uuid;

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
struct Event {
    id: Uuid,
    kind: Kind,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
enum Kind {
    Read,
    Like,
    Love,
    Laugh,
    Wow,
    Celebrate,
    Support,
    Viewed,
}

pub(super) struct Channel {
    bus: broadcast::Sender<Event>,
    rate: Rate,
}

impl Default for Channel {
    fn default() -> Self {
        Self {
            bus: broadcast::channel(96).0,
            rate: Rate::default(),
        }
    }
}

impl Channel {
    pub(super) async fn run(&self, mut socket: WebSocket) {
        let mut receiver = self.bus.subscribe();
        let mut heartbeat = tokio::time::interval(Duration::from_secs(25));
        heartbeat.tick().await;
        let mut waiting_for_pong = false;
        loop {
            let message = tokio::select! {
                inbound = socket.recv() => {
                    match inbound {
                        Some(Ok(Message::Text(text))) => {
                            if text.len() > 256 || self.rate.admit(180).is_err() { return; }
                            let Ok(event) = serde_json::from_str::<Event>(&text) else { return; };
                            if event.id.is_nil() { return; }
                            let _ = self.bus.send(event);
                            continue;
                        }
                        Some(Ok(Message::Pong(_))) => { waiting_for_pong = false; continue; }
                        Some(Ok(Message::Ping(_))) => continue,
                        _ => return,
                    }
                }
                update = receiver.recv() => {
                    let Ok(event) = update else { return; };
                    let Ok(text) = serde_json::to_string(&event) else { return; };
                    Message::Text(text.into())
                }
                _ = heartbeat.tick() => {
                    if waiting_for_pong { return; }
                    waiting_for_pong = true;
                    Message::Ping(Default::default())
                }
            };
            if !matches!(
                timeout(Duration::from_secs(5), socket.send(message)).await,
                Ok(Ok(()))
            ) {
                return;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::{extract::WebSocketUpgrade, routing::get, Router};
    use futures_util::{SinkExt, StreamExt};
    use std::sync::Arc;
    use tokio_tungstenite::{connect_async, tungstenite::Message as ClientMessage};

    #[test]
    fn receipt_schema_rejects_message_content_and_routes() {
        let id = Uuid::new_v4();
        for extra in [
            r#""text":"secret""#,
            r#""owner":"other""#,
            r#""op":"navigate""#,
        ] {
            let value = format!(r#"{{"id":"{id}","kind":"read",{extra}}}"#);
            assert!(serde_json::from_str::<Event>(&value).is_err());
        }
        assert!(
            serde_json::from_str::<Event>(&format!(r#"{{"id":"{id}","kind":"custom"}} "#)).is_err()
        );
    }

    #[tokio::test]
    async fn metadata_reaches_live_peers_and_sender_only_within_one_owner() {
        let shared = Arc::new(Channel::default());
        let unrelated = Channel::default();
        let mut other = unrelated.bus.subscribe();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("ws://{}/events", listener.local_addr().unwrap());
        let channel = shared.clone();
        let app = Router::new().route(
            "/events",
            get(move |upgrade: WebSocketUpgrade| async move {
                upgrade.on_upgrade(move |socket| async move { channel.run(socket).await })
            }),
        );
        let server = tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
        let (mut a, _) = connect_async(&url).await.unwrap();
        let (mut b, _) = connect_async(&url).await.unwrap();
        timeout(Duration::from_secs(2), async {
            while shared.bus.receiver_count() != 2 {
                tokio::task::yield_now().await;
            }
            let id = Uuid::new_v4();
            for kind in [Kind::Read, Kind::Celebrate, Kind::Viewed] {
                let event = Event { id, kind };
                a.send(ClientMessage::text(serde_json::to_string(&event).unwrap()))
                    .await
                    .unwrap();
                for client in [&mut a, &mut b] {
                    let text = client.next().await.unwrap().unwrap().into_text().unwrap();
                    assert_eq!(serde_json::from_str::<Event>(&text).unwrap(), event);
                }
                assert!(other.try_recv().is_err());
            }
        })
        .await
        .unwrap();
        server.abort();
    }
}
