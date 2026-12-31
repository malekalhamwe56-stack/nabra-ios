//! What is on the screen, by the names iOS gives VoiceOver, and which apps there are.
//! `ax` is Freefall's reader (Licenses/Freefall-MIT.txt); so are the element numbers and the launch request here.

use crate::ax::session::{self, Companion, SERVICE, Session};
use crate::ax::{self, AxError, Element, Skeleton, traits};
use crate::link::Tunnel;
use idevice::core_device::{AppServiceClient, CoreDeviceServiceClient};
use idevice::{ReadWrite, RsdService};
use plist::Value;
use serde::Serialize;
use std::time::Duration;

const APPS_SERVICE: &str = "com.apple.coredevice.appservice";
/// iOS starts a new one as soon as somebody asks, so one that is stuck is ended.
const READER: &str = "/AccessibilityAudit.framework/Support/axauditd";
const KILL: u32 = 9;
/// Longer than any page takes that answers at all.
const READ_TIMEOUT: Duration = Duration::from_secs(6);
const MOST_ITEMS: usize = 220;
const LONGEST: usize = 600;

type Stream = Box<dyn ReadWrite>;

#[derive(Debug, Serialize, PartialEq)]
pub struct Page {
    pub app: String,
    pub items: Vec<Item>,
}

#[derive(Debug, Serialize, PartialEq)]
pub struct Item {
    pub role: &'static str,
    pub label: String,
    pub value: String,
    pub secure: bool,
    pub back: bool,
    /// The middle, as a share of the screen.
    pub x: f64,
    pub y: f64,
}

pub struct Eyes {
    session: Session,
    companion: Companion,
    last: Skeleton,
}

/// iOS starts the next reader only ten seconds after it started the last one, however early that one was ended
/// (Freefall, research_notes/2026-12-25-too-fast.md). Giving up sooner looks like a reader that is stuck for good.
const NEXT_READER: Duration = Duration::from_secs(16);
const BETWEEN_GREETINGS: Duration = Duration::from_millis(500);

/// Asks until there is an answer or `patience` is over.
async fn until<T>(patience: Duration, mut ask: impl AsyncFnMut() -> Result<T, AxError>) -> Result<T, AxError> {
    let by = tokio::time::Instant::now() + patience;
    loop {
        match ask().await {
            Err(_) if tokio::time::Instant::now() < by => tokio::time::sleep(BETWEEN_GREETINGS).await,
            answer => return answer,
        }
    }
}

impl Eyes {
    /// `was_ended` when the last reader has just been ended: ending a young one again only takes longer.
    pub async fn open(tunnel: &mut Tunnel, was_ended: bool) -> Result<Self, String> {
        if !was_ended {
            // It is also silent while the app in front is busy, as one that is just starting, so it gets a second chance.
            let mut result = Self::greet(tunnel).await;
            if matches!(result, Err(AxError::Stuck)) {
                result = Self::greet(tunnel).await;
            }
            match result {
                Err(AxError::Stuck | AxError::Closed | AxError::Io(_)) => end_reader(tunnel).await?,
                other => return other.map_err(|e| format!("screen reader: {e}")),
            }
        }
        let tunnel = &*tunnel;
        until(NEXT_READER, async || Self::greet(tunnel).await).await.map_err(|e| format!("screen reader: {e}"))
    }

    async fn greet(tunnel: &Tunnel) -> Result<Self, AxError> {
        let greet = async || Session::open(stream(tunnel, SERVICE).await.map_err(AxError::Bridge)?).await;
        let (session, companion) = session::pair(greet).await?;
        Ok(Self { session, companion, last: Skeleton::default() })
    }

    pub async fn read(&mut self) -> Result<Page, AxError> {
        if self.companion.has_left()
            && let Some(successor) = self.companion.successor().await
        {
            self.session = successor;
        }
        let page = tokio::time::timeout(READ_TIMEOUT, ax::read_front(&self.session, &self.last)).await.map_err(|_| AxError::Stuck)??;
        self.last = Skeleton::of(&page.elements);
        Ok(Page { app: page.bundle_id, items: items(&page.elements) })
    }
}

/// `XCUIElementType` numbers.
mod kind {
    pub const BUTTON: i64 = 9;
    pub const KEYBOARD: i64 = 19;
    pub const KEY: i64 = 20;
    pub const SLIDER: i64 = 33;
    pub const WHEEL: i64 = 39;
    pub const SWITCH: i64 = 40;
    pub const TOGGLE: i64 = 41;
    pub const LINK: i64 = 42;
    pub const IMAGE: i64 = 43;
    pub const ICON: i64 = 44;
    pub const SEARCH: i64 = 45;
    pub const TEXT: i64 = 48;
    pub const FIELD: i64 = 49;
    pub const PASSWORD: i64 = 50;
    pub const TEXT_VIEW: i64 = 52;
    pub const STEPPER: i64 = 79;
}

/// The roles of NabraCore's `ScreenElement`.
fn role(e: &Element) -> Option<&'static str> {
    Some(match e.kind {
        kind::PASSWORD => "field",
        kind::SEARCH => "search",
        _ if e.has(traits::SEARCH_FIELD) => "search",
        kind::FIELD | kind::TEXT_VIEW => "field",
        _ if e.has(traits::TEXT_FIELD) => "field",
        kind::SWITCH | kind::TOGGLE => "toggle",
        _ if e.has(traits::SWITCH) => "toggle",
        kind::SLIDER | kind::WHEEL | kind::STEPPER => "menu",
        kind::LINK => "link",
        _ if e.has(traits::LINK) => "link",
        kind::BUTTON | kind::ICON => "button",
        _ if e.has(traits::BUTTON) || e.has(traits::TAB) => "button",
        _ if e.has(traits::ADJUSTABLE) => "menu",
        kind::TEXT => "text",
        _ if e.has(traits::HEADER) || e.has(traits::TEXT) => "text",
        // A picture without a name says nothing.
        kind::IMAGE if e.label.is_empty() => return None,
        kind::IMAGE => "text",
        // A cell or custom view that VoiceOver reads out.
        _ if !e.label.is_empty() || !e.value.is_empty() => "button",
        _ => return None,
    })
}

/// Everything that can be seen and used, in reading order, without the keyboard's keys and without secrets.
pub fn items(elements: &[Element]) -> Vec<Item> {
    let Some(frame) = elements.first().map(|root| root.frame).filter(|f| f.width > 0.0 && f.height > 0.0) else { return Vec::new() };
    let keyboard = elements.iter().filter(|e| matches!(e.kind, kind::KEYBOARD | kind::KEY) && e.frame.height > 1.0).map(|e| e.frame.y).fold(f64::INFINITY, f64::min);
    let short = |s: &str| s.split_whitespace().collect::<Vec<_>>().join(" ").chars().take(LONGEST).collect::<String>();
    let mut out: Vec<Item> = Vec::new();
    for e in elements.iter().skip(1).filter(|e| e.children.is_empty()) {
        let (cx, cy) = e.frame.center();
        if e.frame.width <= 1.0 || e.frame.height <= 1.0 || !frame.contains((cx, cy)) || cy >= keyboard || e.has(traits::DISABLED) {
            continue;
        }
        let Some(role) = role(e) else { continue };
        let secure = e.kind == kind::PASSWORD;
        let label = short(if e.label.is_empty() { &e.placeholder } else { &e.label });
        let value = if secure { String::new() } else { short(&e.value) };
        if role == "text" && label.is_empty() && value.is_empty() {
            continue;
        }
        let item = Item {
            role,
            label,
            value: if value.is_empty() && e.has(traits::SELECTED) { "selected".into() } else { value },
            secure,
            back: e.has(traits::BACK_BUTTON),
            x: (cx - frame.x) / frame.width,
            y: (cy - frame.y) / frame.height,
        };
        if !out.contains(&item) {
            out.push(item);
        }
        if out.len() == MOST_ITEMS {
            break;
        }
    }
    out
}

async fn stream(tunnel: &Tunnel, name: &str) -> Result<Stream, String> {
    let port = tunnel.handshake.services.get(name).ok_or_else(|| format!("the phone offers no {name}"))?.port;
    Ok(Box::new(tunnel.adapter.clone().connect(port).await.map_err(|e| format!("{name}: {e}"))?))
}

pub async fn end_reader(tunnel: &mut Tunnel) -> Result<(), String> {
    let failed = |e| format!("app service: {e:?}");
    let mut service = AppServiceClient::connect_rsd(&mut tunnel.adapter, &mut tunnel.handshake).await.map_err(failed)?;
    for process in service.list_processes().await.map_err(failed)? {
        if process.executable_url.as_ref().is_some_and(|path| path.relative.ends_with(READER)) {
            service.send_signal(process.pid, KILL).await.map_err(failed)?;
        }
    }
    Ok(())
}

pub async fn list_apps(tunnel: &mut Tunnel) -> Result<String, String> {
    #[derive(Serialize)]
    struct App {
        id: String,
        name: String,
    }
    let failed = |e| format!("app service: {e:?}");
    let mut service = AppServiceClient::connect_rsd(&mut tunnel.adapter, &mut tunnel.handshake).await.map_err(failed)?;
    let apps = service.list_apps(false, true, false, false, true).await.map_err(failed)?;
    let apps: Vec<App> = apps.into_iter().filter(|a| !a.is_hidden).map(|a| App { id: a.bundle_identifier, name: a.name }).collect();
    serde_json::to_string(&apps).map_err(|e| e.to_string())
}

fn dictionary(entries: Vec<(&str, Value)>) -> plist::Dictionary {
    entries.into_iter().map(|(key, value)| (key.to_owned(), value)).collect()
}

/// An empty property list, for launches without special options.
const NO_OPTIONS: &[u8] = b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict/></plist>";

pub async fn launch(tunnel: &mut Tunnel, bundle: &str, link: Option<&str>) -> Result<(), String> {
    let mut options = vec![
        ("arguments", Value::Array(Vec::new())),
        ("environmentVariables", dictionary(Vec::new()).into()),
        ("standardIOUsesPseudoterminals", true.into()),
        ("startStopped", false.into()),
        ("terminateExisting", false.into()),
        ("user", dictionary(vec![("active", true.into())]).into()),
        ("platformSpecificOptions", Value::Data(NO_OPTIONS.to_vec())),
    ];
    options.extend(link.map(|link| ("payloadURL", dictionary(vec![("relative", link.into())]).into())));
    let name = dictionary(vec![("bundleIdentifier", dictionary(vec![("_0", bundle.into())]).into())]);
    let request = dictionary(vec![
        ("applicationSpecifier", name.into()),
        ("options", dictionary(options).into()),
        ("standardIOIdentifiers", dictionary(Vec::new()).into()),
    ]);
    let mut service: CoreDeviceServiceClient<Stream> =
        CoreDeviceServiceClient::new(stream(tunnel, APPS_SERVICE).await?).await.map_err(|e| format!("app service: {e:?}"))?;
    service.invoke_with_plist("com.apple.coredevice.feature.launchapplication", request).await.map_err(|e| format!("open {bundle}: {e:?}"))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ax::{ObjectRef, Rect, blank};

    fn element(id: u64, kind: i64, label: &str, y: f64) -> Element {
        Element { kind, label: label.into(), frame: Rect { x: 0.0, y, width: 400.0, height: 40.0 }, ..blank(ObjectRef { pid: 1, id, is_app: id == 0 }) }
    }

    #[tokio::test(start_paused = true)]
    async fn waits_for_the_reader_that_ios_starts_late() {
        let start = tokio::time::Instant::now();
        let ready = async || if start.elapsed() < Duration::from_secs(10) { Err(AxError::Stuck) } else { Ok(()) };
        assert!(until(NEXT_READER, ready).await.is_ok());
        assert!(until(Duration::from_secs(2), async || Err::<(), _>(AxError::Stuck)).await.is_err());
    }

    #[test]
    fn shows_what_can_be_used_and_no_secret() {
        let mut root = element(0, 2, "App", 0.0);
        root.frame.height = 800.0;
        root.children = vec![ObjectRef { pid: 1, id: 1, is_app: false }];
        let mut password = element(3, kind::PASSWORD, "كلمة السر", 200.0);
        password.value = "hunter2".into();
        let mut off = element(4, kind::BUTTON, "Off", 250.0);
        off.traits = traits::DISABLED;
        let page = [
            root, element(1, kind::BUTTON, "إرسال", 100.0), element(2, kind::IMAGE, "", 150.0), password, off,
            element(5, kind::BUTTON, "", 300.0), element(6, kind::KEY, "q", 600.0), element(7, kind::BUTTON, "Emoji", 700.0), element(8, kind::BUTTON, "far", 900.0),
        ];
        let seen = items(&page);
        assert_eq!(seen.iter().map(|i| (i.role, i.label.as_str())).collect::<Vec<_>>(), [("button", "إرسال"), ("field", "كلمة السر"), ("button", "")]);
        assert_eq!((seen[0].x, seen[0].y, seen[1].secure, seen[1].value.as_str()), (0.5, 0.15, true, ""));
    }
}
