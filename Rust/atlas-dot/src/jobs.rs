use crate::{Fault, Result};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

#[derive(Debug, Copy, Clone, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Reminder,
    Github,
    Wikipedia,
}

#[derive(Debug, Copy, Clone, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Cadence {
    Once,
    Hourly,
    Daily,
    Weekly,
}

impl Cadence {
    fn seconds(self) -> Option<u64> {
        match self {
            Self::Once => None,
            Self::Hourly => Some(3600),
            Self::Daily => Some(86400),
            Self::Weekly => Some(604800),
        }
    }
}

#[derive(Clone, PartialEq, Eq, Deserialize, Serialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct Spec {
    pub id: Uuid,
    pub kind: Kind,
    pub prompt: String,
    pub keywords: String,
    pub cadence: Cadence,
    #[serde(default)]
    pub summarize: bool,
    pub next_run: u64,
}

impl Spec {
    fn validate(&self, now: u64) -> Result<()> {
        if self.prompt.trim().is_empty()
            || self.prompt.len() > 1000
            || self.id.is_nil()
            || self.next_run < now.saturating_sub(300)
            || self.next_run > now + 366 * 86400
        {
            return Err(Fault::Invalid(
                "Check the message and choose a date within a year.",
            ));
        }
        let public = self.keywords.trim();
        let lower = public.to_ascii_lowercase();
        if self.kind == Kind::Reminder {
            if self.summarize || !self.keywords.is_empty() {
                return Err(Fault::Invalid("Reminders do not need keywords."));
            }
        } else if public.is_empty()
            || public.len() > 200
            || public != self.keywords
            || public.chars().any(|c| c.is_control() || "@?=#".contains(c))
            || [
                "gsk_",
                "sk-",
                "ghp_",
                "github_pat_",
                "ctos_",
                "bearer ",
                "://",
                "password:",
                "secret:",
                "token:",
                "api_key:",
                "private key",
            ]
            .iter()
            .any(|s| lower.contains(s))
        {
            return Err(Fault::Invalid(
                "Use plain public keywords up to 200 bytes without links, email or credentials.",
            ));
        }
        Ok(())
    }
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Job {
    #[serde(flatten)]
    spec: Spec,
    paused: bool,
    last_run: Option<u64>,
    last_error: Option<String>,
}

#[derive(Clone, Deserialize, Serialize)]
pub struct Source {
    pub title: String,
    pub url: String,
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Output {
    id: Uuid,
    #[serde(rename = "jobID")]
    job_id: Uuid,
    prompt: String,
    text: String,
    created_at: u64,
    sources: Vec<Source>,
}

#[derive(Default, Clone, Deserialize, Serialize)]
pub struct Snapshot {
    jobs: Vec<Job>,
    outputs: Vec<Output>,
}

#[derive(Clone, Default, Deserialize, Serialize)]
pub struct Ledger {
    pub state: Snapshot,
    manual: Vec<Uuid>,
    active: Option<(Uuid, Uuid)>,
    // Bounded retry windows. Keep identifiers only, never deleted contents.
    requests: Vec<(Uuid, Uuid)>,
    deleted: Vec<Uuid>,
    lookups: Vec<u64>,
}

pub enum Action {
    Add(Spec),
    Pause(Uuid, bool),
    Run(Uuid, Uuid),
    Delete(Uuid),
}

pub struct Work {
    pub spec: Spec,
    pub ticket: Uuid,
    pub limited: bool,
}

impl Ledger {
    pub fn apply(&mut self, action: Action, now: u64) -> Result<bool> {
        match action {
            Action::Add(spec) => {
                if let Some(job) = self.state.jobs.iter().find(|job| job.spec.id == spec.id) {
                    let mut existing = job.spec.clone();
                    existing.next_run = spec.next_run; // the worker advances this field
                    if existing == spec {
                        return Ok(false);
                    }
                    return Err(Fault::Conflict);
                }
                if self.deleted.contains(&spec.id) {
                    return Err(Fault::Conflict);
                }
                spec.validate(now)?;
                if self.state.jobs.len() >= 24 {
                    return Err(Fault::Invalid(
                        "Remove a task first. The account limit is 24.",
                    ));
                }
                self.state.jobs.push(Job {
                    spec,
                    paused: false,
                    last_run: None,
                    last_error: None,
                });
            }
            Action::Pause(id, paused) => {
                let job = self
                    .state
                    .jobs
                    .iter_mut()
                    .find(|j| j.spec.id == id)
                    .ok_or(Fault::Missing)?;
                let unchanged = job.paused == paused
                    && !(paused
                        && (self.manual.contains(&id)
                            || self.active.is_some_and(|(i, _)| i == id)));
                if unchanged {
                    return Ok(false);
                }
                job.paused = paused;
                if paused {
                    self.invalidate(id);
                }
            }
            Action::Delete(id) => {
                if !self.state.jobs.iter().any(|j| j.spec.id == id) {
                    return Ok(false);
                }
                self.invalidate(id);
                self.state.jobs.retain(|j| j.spec.id != id);
                self.state.outputs.retain(|o| o.job_id != id);
                self.deleted.insert(0, id);
                self.deleted.truncate(96);
            }
            Action::Run(id, request_id) => {
                if request_id.is_nil() {
                    return Err(Fault::Invalid("Missing request ID."));
                }
                if self.requests.contains(&(id, request_id)) {
                    return Ok(false);
                }
                let job = self
                    .state
                    .jobs
                    .iter()
                    .find(|j| j.spec.id == id)
                    .ok_or(Fault::Missing)?;
                if self.manual.contains(&id)
                    || self.active.is_some_and(|(i, _)| i == id)
                    || job.spec.kind != Kind::Reminder && job.last_run.is_some_and(|t| now < t + 20)
                {
                    return Err(Fault::Busy);
                }
                self.requests.insert(0, (id, request_id));
                self.requests.truncate(96);
                self.manual.push(id);
            }
        }
        Ok(true)
    }

    fn invalidate(&mut self, id: Uuid) {
        self.manual.retain(|i| *i != id);
        if self.active.is_some_and(|(i, _)| i == id) {
            self.active = None;
        }
    }

    // Claim and persist before any external request. A restart can recover
    // interrupted work without replaying a dispatched network lookup.
    pub fn claim(&mut self, now: u64) -> Option<Work> {
        if self.active.is_some() {
            return None;
        }
        let job = self
            .state
            .jobs
            .iter_mut()
            .filter(|j| self.manual.contains(&j.spec.id) || (!j.paused && j.spec.next_run <= now))
            .min_by_key(|j| (j.spec.kind != Kind::Reminder, j.spec.next_run))?;
        let spec = job.spec.clone();
        self.manual.retain(|id| *id != spec.id);
        job.last_run = Some(now);
        job.last_error = None;
        match spec.cadence.seconds() {
            None => job.paused = true,
            Some(step) if spec.next_run <= now => {
                job.spec.next_run += (1 + (now - spec.next_run) / step) * step
            }
            _ => (),
        }
        self.lookups.retain(|time| *time + 3600 > now);
        let limited = spec.kind != Kind::Reminder && self.lookups.len() >= 40;
        if !limited && spec.kind != Kind::Reminder {
            self.lookups.push(now);
        }
        let ticket = Uuid::new_v4();
        self.active = Some((spec.id, ticket));
        Some(Work {
            spec,
            ticket,
            limited,
        })
    }

    pub fn finish(
        &mut self,
        ticket: Uuid,
        result: std::result::Result<(String, Vec<Source>), &'static str>,
        now: u64,
    ) -> bool {
        let Some((id, expected)) = self.active else {
            return false;
        };
        if ticket != expected {
            return false;
        }
        self.active = None;
        let Some(job) = self.state.jobs.iter_mut().find(|j| j.spec.id == id) else {
            return false;
        };
        match result {
            Ok((text, sources)) => {
                self.state.outputs.insert(
                    0,
                    Output {
                        id: ticket,
                        job_id: id,
                        prompt: job.spec.prompt.clone(),
                        text,
                        sources,
                        created_at: now,
                    },
                );
                self.state.outputs.truncate(48);
            }
            Err(why) => job.last_error = Some(why.into()),
        }
        true
    }

    pub fn recover(&mut self) -> bool {
        if let Some((_, ticket)) = self.active {
            return self.finish(ticket, Err("Run interrupted. Choose Run now to retry."), 0);
        }
        false
    }
}
