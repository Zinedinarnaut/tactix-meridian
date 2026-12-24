use super::*;
use axum::body::{Body, to_bytes};
use axum::http::Request;
use tower::ServiceExt;
use webauthn_authenticator_rs::{prelude::WebauthnAuthenticator, softpasskey::SoftPasskey};

const HOST: &str = "accounts.example.test";
const ORIGIN: &str = "https://accounts.example.test";

#[test]
fn rejects_unstable_non_web_or_ambiguous_passkey_origins() {
    assert_eq!(stable_origin(ORIGIN).unwrap().host_str(), Some(HOST));
    for value in [
        "https://atlas.trycloudflare.com",
        "https://trycloudflare.com",
        "http://accounts.example.test",
        "https://localhost",
        "https://127.0.0.1",
        "https://[::1]",
        "https://8.8.8.8",
        "https://atlas.home.local",
        "https://accounts.example.test./",
        "https://accounts.example.test/verify",
        "https://accounts.example.test/?test=1",
        "https://accounts.example.test/#a",
        "https://someone:fixture@accounts.example.test",
    ] {
        assert!(stable_origin(value).is_none(), "{value}");
    }
}

#[test]
fn bound_native_proof_session_and_time_window_gate_flow_exchange() {
    let correct = opaque_token();
    let flow_id = opaque_token();
    let real_user = User {
        id: Uuid::new_v4().to_string(),
        username: "test-account".into(),
        display_name: "Test account".into(),
        role: "member".into(),
        scopes: vec!["browser:session".into()],
    };
    let mut identity = Identity {
        user: real_user.clone(),
        session: auth::SessionInfo {
            id: Uuid::new_v4().to_string(),
            access_expires_at: String::new(),
            refresh_expires_at: String::new(),
        },
    };
    let mut flows = Flows::default();
    flows
        .insert(
            flow_id.clone(),
            Flow {
                expires: Instant::now() + FLOW_TTL,
                app_proof: challenge(&correct),
                user_id: real_user.id,
                password_epoch: String::new(),
                enrollment: Some(Enrollment {
                    session_id: identity.session.id.clone(),
                    name: "Fixture key".into(),
                }),
                step: Step::Failed,
            },
        )
        .unwrap();
    assert_eq!(
        flows
            .exchange(&flow_id, &opaque_token(), Some(&identity))
            .err()
            .unwrap()
            .status(),
        403
    );
    assert_eq!(
        flows
            .exchange(&flow_id, &correct, None)
            .err()
            .unwrap()
            .status(),
        401
    );
    let wrong_session = identity.session.id.clone();
    identity.session.id = Uuid::new_v4().to_string();
    assert_eq!(
        flows
            .exchange(&flow_id, &correct, Some(&identity))
            .err()
            .unwrap()
            .status(),
        401
    );
    identity.session.id = wrong_session;
    assert!(
        flows
            .exchange(&flow_id, &correct, Some(&identity))
            .unwrap()
            .is_some()
    );
    assert_eq!(
        flows
            .exchange(&flow_id, &correct, Some(&identity))
            .err()
            .unwrap()
            .status(),
        410
    );
    let expired = opaque_token();
    flows
        .insert(
            expired.clone(),
            Flow {
                expires: Instant::now() - Duration::from_secs(1),
                app_proof: challenge(&correct),
                user_id: identity.user.id,
                password_epoch: String::new(),
                enrollment: None,
                step: Step::Failed,
            },
        )
        .unwrap();
    assert_eq!(
        flows
            .exchange(&expired, &correct, None)
            .err()
            .unwrap()
            .status(),
        410
    );
}

async fn hit(
    app: &Router,
    method: &str,
    path: &str,
    body: Option<Value>,
    access_token: Option<&str>,
    origin: Option<&str>,
) -> (u16, HeaderMap, Value) {
    let mut req = Request::builder()
        .method(method)
        .uri(path)
        .header("Host", HOST)
        .header("Content-Type", "application/json");
    if let Some(token) = access_token {
        req = req.header("Authorization", format!("Bearer {token}"));
    }
    if let Some(origin) = origin {
        req = req.header("Origin", origin);
    }
    let mut req = req
        .body(Body::from(
            body.map(|body| body.to_string()).unwrap_or_default(),
        ))
        .unwrap();
    req.extensions_mut().insert(ConnectInfo(
        "192.0.2.32:20001".parse::<SocketAddr>().unwrap(),
    ));
    let response = app.clone().oneshot(req).await.unwrap();
    let status = response.status().as_u16();
    let headers = response.headers().to_owned();
    let body = to_bytes(response.into_body(), BODY_LIMIT).await.unwrap();
    let value = serde_json::from_slice(&body)
        .unwrap_or_else(|_| Value::String(String::from_utf8_lossy(&body).into_owned()));
    (status, headers, value)
}

#[tokio::test]
async fn disabled_public_routes_expose_only_unavailable_capability() {
    let app = crate::public_accounts::application(Default::default(), HOST.into(), false);
    let (status, _, value) = hit(&app, "GET", STATUS, None, None, None).await;
    assert_eq!(status, 200);
    assert_eq!(value, json!({"available":false}));
    for (method, route) in [
        ("GET", VERIFY),
        ("GET", SCRIPT),
        ("POST", START),
        ("POST", OPTIONS),
    ] {
        assert_eq!(hit(&app, method, route, None, None, None).await.0, 404);
    }
    assert_eq!(
        hit(&app, "GET", STATUS, None, None, Some(ORIGIN)).await.0,
        403
    );
}

fn field<'a>(value: &'a Value, key: &str) -> &'a str {
    value
        .pointer(key)
        .and_then(Value::as_str)
        .expect("valid response field")
}

#[tokio::test]
#[ignore = "requires explicit disposable CTOS_TEST_DATA_SERVICES_CONFIG (ctos_test_* and Redis15)"]
async fn atlas_virtual_authenticator_lifecycle_requires_original_proof_and_live_key() {
    let path = std::env::var_os("CTOS_TEST_DATA_SERVICES_CONFIG")
        .expect("explicit disposable runtime required");
    let data = auth::DataServicesConfig::from_file(std::path::Path::new(&path))
        .expect("private test runtime");
    assert!(
        Url::parse(&data.postgres_url)
            .unwrap()
            .path()
            .starts_with("/ctos_test_")
    );
    assert_eq!(Url::parse(&data.redis_url).unwrap().path(), "/15");
    let id = Uuid::new_v4().simple().to_string();
    let username = format!("key_{}", &id[..20]);
    let namespace = format!("ctos:auth:test:passkey:{id}");
    let auth = auth::Service::open_with_namespace(&data.postgres_url, &data.redis_url, &namespace)
        .await
        .unwrap();
    auth.run(|_, db, _| {
        db.batch_execute(include_str!("../passkey_schema.sql"))
            .map_err(|_| auth::unavailable())?;
        Ok(())
    })
    .await
    .unwrap();
    assert!(
        Service::open(auth.clone(), "https://atlas.trycloudflare.com")
            .await
            .unwrap()
            .is_none()
    );
    let keys = Service::open(auth.clone(), ORIGIN).await.unwrap().unwrap();
    let app = crate::public_accounts::application(
        crate::public_accounts::Services {
            auth: Some(auth.clone()),
            passkeys: Some(keys),
            ..Default::default()
        },
        HOST.into(),
        true,
    );
    let origin = Url::parse(ORIGIN).unwrap();
    let (status, _, value) = hit(&app, "GET", STATUS, None, None, None).await;
    assert_eq!((status, value), (200, json!({"available":true})));
    let (status, headers, page) = hit(&app, "GET", VERIFY, None, None, None).await;
    assert_eq!(status, 200);
    assert!(page.as_str().unwrap().contains("security key"));
    assert!(
        headers["content-security-policy"]
            .to_str()
            .unwrap()
            .contains("script-src 'self'")
    );
    assert_eq!(headers["referrer-policy"], "no-referrer");
    assert_eq!(headers["cache-control"], "no-store");

    let password = "Synthetic disposable Atlas key fixture 53!";
    let (status, _, created) = hit(&app, "POST", "/v1/browser/auth/register", Some(json!({
        "username":username,"password":password,"displayName":"Passkey fixture","deviceName":"Fixture"
    })), None, None).await;
    assert_eq!(status, 200);
    let original_account = field(&created, "/user/id");
    let access = field(&created, "/session/accessToken");
    let (status, _, extra) = hit(
        &app,
        "POST",
        "/v1/browser/auth/login",
        Some(json!({
            "username":username, "password":password, "deviceName":"Fixture second session"
        })),
        None,
        None,
    )
    .await;
    assert_eq!(status, 200);
    let alternate_access = field(&extra, "/session/accessToken");
    let verifier = opaque_token();
    let mut enroll = json!({"kind":"register","name":"Fixture security key","password":password,"codeChallenge":challenge(&verifier)});
    let mut bad_password = enroll.clone();
    bad_password["password"] = json!("wrong fixture password");
    assert_eq!(
        hit(&app, "POST", START, Some(bad_password), Some(access), None)
            .await
            .0,
        403
    );
    assert_eq!(
        hit(
            &app,
            "POST",
            START,
            Some(enroll.clone()),
            Some(access),
            Some(ORIGIN)
        )
        .await
        .0,
        403
    );
    let (status, _, enrollment) = hit(
        &app,
        "POST",
        START,
        Some(enroll.clone()),
        Some(access),
        None,
    )
    .await;
    assert_eq!(status, 200);
    let flow = field(&enrollment, "/flowId");
    let browser_flow = json!({"flowId":flow});
    let native_flow = json!({"flowId":flow, "codeVerifier":verifier});
    assert_eq!(
        hit(
            &app,
            "POST",
            OPTIONS,
            Some(browser_flow.clone()),
            None,
            Some("https://foreign.example.test")
        )
        .await
        .0,
        403
    );
    assert_eq!(
        hit(
            &app,
            "POST",
            OPTIONS,
            Some(browser_flow.clone()),
            None,
            None
        )
        .await
        .0,
        403
    );
    let (status, _, mut options) = hit(
        &app,
        "POST",
        OPTIONS,
        Some(browser_flow.clone()),
        None,
        Some(ORIGIN),
    )
    .await;
    assert_eq!(status, 200);
    assert_eq!(
        options.as_object_mut().unwrap().remove("kind"),
        Some(json!("register"))
    );
    assert_eq!(
        options["publicKey"]["authenticatorSelection"]["userVerification"],
        "required"
    );
    assert_eq!(
        hit(
            &app,
            "POST",
            OPTIONS,
            Some(browser_flow.clone()),
            None,
            Some(ORIGIN)
        )
        .await
        .0,
        410
    );
    let (_, _, waiting) = hit(
        &app,
        "POST",
        EXCHANGE,
        Some(native_flow.clone()),
        Some(access),
        None,
    )
    .await;
    assert_eq!(waiting["status"], "pending");
    let mut authenticator = SoftPasskey::new(true);
    let registered = authenticator
        .do_registration(origin.clone(), serde_json::from_value(options).unwrap())
        .unwrap();
    let ready = json!({"flowId":flow,"credential":registered});
    let (status, _, result) = hit(
        &app,
        "POST",
        FINISH,
        Some(ready.clone()),
        None,
        Some(ORIGIN),
    )
    .await;
    assert_eq!(status, 204);
    assert_eq!(result, Value::String(String::new()));
    assert_eq!(
        hit(&app, "POST", FINISH, Some(ready), None, Some(ORIGIN))
            .await
            .0,
        410
    );
    let (_, _, before_commit) = hit(&app, "GET", CREDENTIALS, None, Some(access), None).await;
    assert_eq!(before_commit["credentials"], json!([]));
    assert_eq!(
        hit(
            &app,
            "POST",
            EXCHANGE,
            Some(json!({"flowId":flow,"codeVerifier":opaque_token()})),
            Some(access),
            None
        )
        .await
        .0,
        403
    );
    assert_eq!(
        hit(
            &app,
            "POST",
            EXCHANGE,
            Some(native_flow.clone()),
            Some(alternate_access),
            None
        )
        .await
        .0,
        401
    );
    let (status, _, result) = hit(
        &app,
        "POST",
        EXCHANGE,
        Some(native_flow.clone()),
        Some(access),
        None,
    )
    .await;
    assert_eq!((status, result), (200, json!({"status":"complete"})));
    assert_eq!(
        hit(
            &app,
            "POST",
            EXCHANGE,
            Some(native_flow),
            Some(access),
            None
        )
        .await
        .0,
        410
    );
    let (_, _, list) = hit(&app, "GET", CREDENTIALS, None, Some(access), None).await;
    let key_id = field(&list, "/credentials/0/id");
    assert!(Uuid::parse_str(key_id).is_ok());
    assert_eq!(list["credentials"][0]["name"], "Fixture security key");
    let enrollment_verifier = opaque_token();
    enroll["codeChallenge"] = json!(challenge(&enrollment_verifier));

    for revoke_key in [false, true] {
        let verifier = opaque_token();
        let (status, _, start) = hit(
            &app,
            "POST",
            START,
            Some(json!({
                "kind":"signIn","username":username,"codeChallenge":challenge(&verifier)
            })),
            None,
            None,
        )
        .await;
        assert_eq!(status, 200);
        let flow = field(&start, "/flowId");
        let (status, _, mut options) = hit(
            &app,
            "POST",
            OPTIONS,
            Some(json!({"flowId":flow})),
            None,
            Some(ORIGIN),
        )
        .await;
        assert_eq!(status, 200);
        assert_eq!(
            options.as_object_mut().unwrap().remove("kind"),
            Some(json!("signIn"))
        );
        assert_eq!(options["publicKey"]["userVerification"], "required");
        let assertion = authenticator
            .do_authentication(origin.clone(), serde_json::from_value(options).unwrap())
            .unwrap();
        let (status, _, _) = hit(
            &app,
            "POST",
            FINISH,
            Some(json!({"flowId":flow,"credential":assertion})),
            None,
            Some(ORIGIN),
        )
        .await;
        assert_eq!(status, 204);
        if revoke_key {
            assert_eq!(
                hit(
                    &app,
                    "POST",
                    REMOVE,
                    Some(json!({"id":key_id,"password":"wrong fixture password"})),
                    Some(access),
                    None
                )
                .await
                .0,
                403
            );
            assert_eq!(
                hit(
                    &app,
                    "POST",
                    REMOVE,
                    Some(json!({"id":key_id,"password":password})),
                    Some(access),
                    None
                )
                .await
                .0,
                204
            );
        }
        let exchange = json!({"flowId":flow,"codeVerifier":verifier});
        let (status, _, result) =
            hit(&app, "POST", EXCHANGE, Some(exchange.clone()), None, None).await;
        if revoke_key {
            assert_eq!(status, 403);
        } else {
            assert_eq!(status, 200);
            assert_eq!(result["status"], "complete");
            assert_eq!(field(&result, "/account/user/id"), original_account);
            assert_eq!(
                hit(
                    &app,
                    "GET",
                    "/v1/browser/auth/me",
                    None,
                    Some(field(&result, "/account/session/accessToken")),
                    None
                )
                .await
                .0,
                200
            );
        }
        assert_eq!(
            hit(&app, "POST", EXCHANGE, Some(exchange), None, None)
                .await
                .0,
            410
        );
    }
    let (_, _, list) = hit(&app, "GET", CREDENTIALS, None, Some(access), None).await;
    assert_eq!(list["credentials"], json!([]));
    assert_eq!(
        hit(
            &app,
            "POST",
            START,
            Some(json!({
                "kind":"signIn","username":username,"codeChallenge":challenge(&opaque_token())
            })),
            None,
            None
        )
        .await
        .0,
        404
    );

    // Sign-in proof and a still-valid bearer cannot complete an enrollment
    // once its already-verified account password has changed.
    let (status, _, replacement) = hit(&app, "POST", START, Some(enroll), Some(access), None).await;
    assert_eq!(status, 200);
    let flow = field(&replacement, "/flowId");
    let (status, _, mut options) = hit(
        &app,
        "POST",
        OPTIONS,
        Some(json!({"flowId":flow})),
        None,
        Some(ORIGIN),
    )
    .await;
    assert_eq!(status, 200);
    options.as_object_mut().unwrap().remove("kind");
    let credential = authenticator
        .do_registration(origin, serde_json::from_value(options).unwrap())
        .unwrap();
    assert_eq!(
        hit(
            &app,
            "POST",
            FINISH,
            Some(json!({"flowId":flow,"credential":credential})),
            None,
            Some(ORIGIN)
        )
        .await
        .0,
        204
    );
    let user_id = original_account.to_owned();
    auth.run(move |_, db, _| {
        let mut transaction = db.transaction().map_err(|_| auth::unavailable())?;
        auth::lock_atlas_user(&mut transaction, &user_id)?;
        transaction.execute("UPDATE auth.users SET password_hash = password_hash || '-fixture-changed' WHERE id = $1", &[&user_id])
            .map_err(|_| auth::unavailable())?;
        transaction.commit().map_err(|_| auth::unavailable())
    }).await.unwrap();
    assert_eq!(
        hit(
            &app,
            "POST",
            EXCHANGE,
            Some(json!({"flowId":flow,"codeVerifier":enrollment_verifier})),
            Some(access),
            None
        )
        .await
        .0,
        403
    );
    assert_eq!(
        hit(&app, "GET", CREDENTIALS, None, Some(access), None)
            .await
            .2["credentials"],
        json!([])
    );
}
