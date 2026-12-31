//! One connection to the phone's developer services: pairing, tunnel, and the input service.
//!
//! The app doesn't see the screen through here: a screenshot takes most of a second, and while the display
//! service streams video iOS silences the microphone for every app. The probe takes screenshots to check its steps.

use crate::ddi;
use idevice::{
    ReadWrite, RsdService,
    core_device::{
        GENERAL_PASTEBOARD, ImageFormat, PasteboardServiceClient, ScreenCaptureServiceClient,
        hid::{ButtonState, DigitizerEdge, DigitizerEventType, DigitizerTarget, IndigoHidClient},
    },
    remote_pairing::{RemotePairingClient, RpPairingFile, RpPairingSocket, connect_tls_psk_tunnel_native},
    rsd::RsdHandshake,
    tcp::{adapter::Adapter, handle::AdapterHandle},
};
use std::net::IpAddr;
use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;
use tokio::{net::TcpStream, sync::Notify, time::Instant};

/// The usual port of the RemotePairing service; iOS gives it the next free one.
pub const RP_PORT: u16 = 49152;
/// Name the pairing was made under.
pub const RP_HOST: &str = "skydive";
/// How long an app that has left the front gets to fall asleep before the screen is read.
const LEAVING: Duration = Duration::from_millis(600);
/// How long the phone's services get to answer, apart from loading the disk image.
pub const OPEN_TIMEOUT: Duration = Duration::from_secs(20);

/// Set once the link stops working; the owner then opens a new one.
#[derive(Default)]
pub struct Dead {
    flag: AtomicBool,
    pub notify: Notify,
}

impl Dead {
    pub fn set(&self) {
        if !self.flag.swap(true, Ordering::SeqCst) {
            self.notify.notify_one();
        }
    }

    pub fn is_set(&self) -> bool {
        self.flag.load(Ordering::SeqCst)
    }
}

/// How long a port that takes the connection gets to prove it is the pairing service.
const VERIFY_TIMEOUT: Duration = Duration::from_secs(5);
/// How many ports are knocked on at once in a search.
const BATCH: usize = 256;
/// How long to wait for the internet before loading the disk image: Apple signs each load. On cellular the
/// phone may just have been taken offline to wake its pairing service.
pub const ONLINE_TIMEOUT: Duration = Duration::from_secs(120);

enum Knock {
    Open(TcpStream),
    Closed(String),
    Silent,
}

async fn knock(host: IpAddr, port: u16) -> Knock {
    match tokio::time::timeout(Duration::from_secs(2), TcpStream::connect((host, port))).await {
        Ok(Ok(s)) => Knock::Open(s),
        Ok(Err(e)) => Knock::Closed(format!("pairing service: {e}")),
        Err(_) => Knock::Silent,
    }
}

async fn verify(stream: TcpStream, port: u16, rp_path: &str) -> Result<RemotePairingClient<RpPairingSocket<TcpStream>>, String> {
    let mut file = RpPairingFile::read_from_file(rp_path).await.map_err(|e| format!("pairing file: {e:?}"))?;
    let mut pairing = RemotePairingClient::new(RpPairingSocket::new(stream), RP_HOST);
    match tokio::time::timeout(VERIFY_TIMEOUT, pairing.connect(&mut file, async || String::new())).await {
        Ok(Ok(())) => Ok(pairing),
        Ok(Err(e)) => Err(format!("pair verify on {port}: {e:?}")),
        Err(_) => Err(format!("pair verify on {port}: timed out")),
    }
}

/// The ports of `range` that take a connection. A closed port refuses at once, so all of them take seconds.
async fn open_ports(host: IpAddr, range: std::ops::RangeInclusive<u16>) -> Vec<u16> {
    let mut open = Vec::new();
    for batch in range.collect::<Vec<_>>().chunks(BATCH) {
        let knocks = batch.iter().map(|&p| async move { matches!(knock(host, p).await, Knock::Open(_)).then_some(p) });
        open.extend(futures_util::future::join_all(knocks).await.into_iter().flatten());
    }
    open
}

/// The pairing service at `port`. With port 0 it is looked for: at the usual port, then at every port iOS
/// gives out, because after some time without a restart the service can move anywhere among them.
async fn pair(host: IpAddr, port: u16, rp_path: &str) -> Result<RemotePairingClient<RpPairingSocket<TcpStream>>, String> {
    let first = if port == 0 { RP_PORT } else { port };
    let mut why = match knock(host, first).await {
        Knock::Open(stream) => match verify(stream, first, rp_path).await {
            Ok(pairing) => return Ok(pairing),
            Err(e) => e,
        },
        Knock::Closed(e) => e,
        // The VPN carries nothing, and the other ports would be the same.
        Knock::Silent => return Err("pairing service: no answer".into()),
    };
    if port == 0 {
        for p in open_ports(host, RP_PORT + 1..=u16::MAX).await {
            let Knock::Open(stream) = knock(host, p).await else { continue };
            match verify(stream, p, rp_path).await {
                Ok(pairing) => return Ok(pairing),
                // Something else may listen there: the reason stays the first one, with this beside it.
                Err(e) => why = format!("{why}; {e}"),
            }
        }
    }
    Err(why)
}

/// Waits until Apple's signing server can be reached, or gives up waiting and lets the load say what is wrong.
async fn online() {
    let by = Instant::now() + ONLINE_TIMEOUT;
    while Instant::now() < by {
        if let Ok(Ok(_)) = tokio::time::timeout(Duration::from_secs(5), TcpStream::connect(("gs.apple.com", 443))).await {
            return;
        }
        tokio::time::sleep(Duration::from_secs(1)).await;
    }
}

/// The way in to the phone's developer services: the pairing, the tunnel it opens, and what the phone offers.
pub struct Tunnel {
    _pairing: RemotePairingClient<RpPairingSocket<TcpStream>>,
    pub adapter: AdapterHandle,
    pub handshake: RsdHandshake,
    rsd_port: u16,
}

impl Tunnel {
    pub async fn open(host: IpAddr, port: u16, rp_path: &str) -> Result<Self, String> {
        let mut pairing = pair(host, port, rp_path).await?;
        let port = pairing.create_tcp_listener().await.map_err(|e| format!("tunnel listener: {e:?}"))?;
        let stream = TcpStream::connect((host, port)).await.map_err(|e| format!("tunnel port: {e}"))?;
        let tunnel = connect_tls_psk_tunnel_native(stream, pairing.encryption_key())
            .await
            .map_err(|e| format!("tunnel: {e:?}"))?;
        let client_ip: IpAddr = tunnel.info.client_address.parse().map_err(|e| format!("tunnel address: {e}"))?;
        let server_ip: IpAddr = tunnel.info.server_address.parse().map_err(|e| format!("tunnel address: {e}"))?;
        let (mtu, rsd_port) = (tunnel.info.mtu as usize, tunnel.info.server_rsd_port);
        let mut adapter = Adapter::new(Box::new(tunnel.into_inner()), client_ip, server_ip);
        adapter.set_mss(mtu.min(8192) - 60);
        let mut adapter = adapter.to_async_handle();
        let stream = adapter.connect(rsd_port).await.map_err(|e| format!("rsd: {e:?}"))?;
        let handshake = RsdHandshake::new(stream).await.map_err(|e| format!("rsd handshake: {e:?}"))?;
        Ok(Self { _pairing: pairing, adapter, handshake, rsd_port })
    }

    /// Asks the phone again what it offers, as after the disk image loads.
    pub async fn rediscover(&mut self) -> Result<(), String> {
        let stream = self.adapter.connect(self.rsd_port).await.map_err(|e| format!("rsd: {e:?}"))?;
        self.handshake = RsdHandshake::new(stream).await.map_err(|e| format!("rsd handshake: {e:?}"))?;
        Ok(())
    }
}

pub struct Link {
    tunnel: Tunnel,
    /// Touches, keys and buttons all go to one service, which takes them with no video of the screen running:
    /// that video would silence the microphone.
    input: IndigoHidClient<Box<dyn ReadWrite>>,
    /// Whether the finger is down.
    down: bool,
    /// How many touches, keys and button presses have gone out.
    pub sent: u64,
    /// Opened the first time a screenshot is taken.
    screen: Option<ScreenCaptureServiceClient<Box<dyn ReadWrite>>>,
    /// Opened the first time text is copied.
    clipboard: Option<PasteboardServiceClient<Box<dyn ReadWrite>>>,
    /// Opened the first time the page is read.
    eyes: Option<crate::screen::Eyes>,
    /// When another app was last brought to the front.
    left_at: Option<Instant>,
    pub dead: Arc<Dead>,
}

impl Link {
    /// `disk_image` is where the downloaded disk image is, loaded if the phone has none (`ddi::load`).
    /// `note` hears "tunnel up" once the phone has let us in, before the disk image and the rest.
    pub async fn open(host: IpAddr, port: u16, rp_path: &str, disk_image: Option<&Path>, note: &(dyn Fn(&str) + Send + Sync)) -> Result<Self, String> {
        let late = |_| "timed out reaching the phone's services".to_string();
        let mut by = Instant::now() + OPEN_TIMEOUT;
        let mut tunnel = tokio::time::timeout_at(by, Tunnel::open(host, port, rp_path)).await.map_err(late)??;
        note("tunnel up");
        if !tunnel.handshake.services.contains_key(ddi::INPUT_SERVICE) {
            let dir = disk_image.ok_or("the developer disk image isn't loaded")?;
            online().await;
            tokio::time::timeout(ddi::LOAD_TIMEOUT, ddi::load(&mut tunnel, dir)).await.map_err(|_| "disk image: timed out")??;
            by = Instant::now() + OPEN_TIMEOUT;
        }
        let (adapter, handshake) = (&mut tunnel.adapter, &mut tunnel.handshake);
        let input = tokio::time::timeout_at(by, IndigoHidClient::connect_rsd(adapter, handshake))
            .await
            .map_err(late)?
            .map_err(|e| format!("input service: {e:?}"))?;
        let dead = Arc::new(Dead::default());
        Ok(Self { tunnel, input, down: false, sent: 0, screen: None, clipboard: None, eyes: None, left_at: None, dead })
    }

    /// The screen as a PNG, the only format the service gives.
    pub async fn screenshot(&mut self) -> Result<Vec<u8>, String> {
        if self.screen.is_none() {
            let client = ScreenCaptureServiceClient::connect_rsd(&mut self.tunnel.adapter, &mut self.tunnel.handshake)
                .await
                .map_err(|e| format!("screenshot service: {e:?}"))?;
            self.screen = Some(client);
        }
        let Some(screen) = self.screen.as_mut() else { return Err("screenshot service: not open".into()) };
        match tokio::time::timeout(SHOT_TIMEOUT, screen.take_screenshot(None, ImageFormat::Png)).await {
            Ok(Ok(png)) => Ok(png),
            Ok(Err(e)) => Err(format!("screenshot: {e:?}")),
            Err(_) => Err("screenshot: timed out".into()),
        }
    }

    /// One sample of the finger: down or moved when `touching`, else the lift. A lift with no finger down
    /// touches nothing.
    pub async fn touch(&mut self, touching: bool, x: u16, y: u16) -> Result<(), String> {
        if !touching {
            self.down = false;
            return self.finger(DigitizerEventType::End, x, y).await;
        }
        if !self.down {
            // A finger counts as down once it has also said where it is, so the two go out together.
            self.finger(DigitizerEventType::Start, x, y).await?;
            self.down = true;
        }
        self.finger(DigitizerEventType::Position, x, y).await
    }

    async fn finger(&mut self, event: DigitizerEventType, x: u16, y: u16) -> Result<(), String> {
        // The service takes a place as a share of the screen's width and height.
        let share = |v: u16| f64::from(v) / 65535.0;
        self.input
            .send_digitizer((share(x), share(y)), None, event, DigitizerEdge::None, DigitizerTarget::MainScreen)
            .await
            .map_err(|e| self.lost(format!("touch: {e:?}")))?;
        self.sent += 1;
        Ok(())
    }

    /// A finger put down at the first point, or moved there if it is down, and moved through the rest on
    /// time. It stays down, so what a long press brings up shows while it is held.
    pub async fn drag(&mut self, points: &[(u16, u16, u32)]) -> Result<(), String> {
        let start = Instant::now();
        for (x, y, at_ms) in filled(points) {
            tokio::time::sleep_until(start + Duration::from_millis(at_ms.into())).await;
            self.touch(true, x, y).await?;
        }
        Ok(())
    }

    /// The finger that is down moved through the points on time and lifted at the last. With no finger down,
    /// as on a link opened since the press, only the lift goes out: it must not press anything.
    pub async fn lift(&mut self, points: &[(u16, u16, u32)]) -> Result<(), String> {
        let Some(&last) = points.last() else { return Ok(()) };
        if self.down {
            self.drag(points).await?;
        }
        self.touch(false, last.0, last.1).await
    }

    /// A finger put down at the first point, moved through the rest on time, and lifted at the last.
    pub async fn stroke(&mut self, points: &[(u16, u16, u32)]) -> Result<(), String> {
        let Some(&last) = points.last() else { return Ok(()) };
        self.drag(points).await?;
        self.touch(false, last.0, last.1).await
    }

    /// A keyboard key (HID keyboard page usage) going down or up.
    pub async fn key(&mut self, usage: u16, down: bool) -> Result<(), String> {
        let state = if down { ButtonState::Down } else { ButtonState::Up };
        self.input.send_keyboard(usage.into(), state).await.map_err(|e| self.lost(format!("key: {e:?}")))?;
        self.sent += 1;
        Ok(())
    }

    /// A hardware button pressed and let go, `times` in a row: two presses of Home open the app switcher.
    pub async fn button(&mut self, page: u16, usage: u16, times: u32) -> Result<(), String> {
        for press in 0..times.max(1) {
            if press > 0 {
                tokio::time::sleep(PRESS_GAP).await;
            }
            self.input.send_button(page.into(), usage.into(), ButtonState::Down).await.map_err(|e| self.lost(format!("button: {e:?}")))?;
            self.sent += 1;
            tokio::time::sleep(Duration::from_millis(50)).await;
            self.input.send_button(page.into(), usage.into(), ButtonState::Up).await.map_err(|e| self.lost(format!("button: {e:?}")))?;
            self.sent += 1;
        }
        self.left_at = Some(Instant::now());
        Ok(())
    }

    /// Puts `text` on the phone's clipboard in place of what was there. Cmd+V then enters it, which is how text
    /// gets typed that a US keyboard has no keys for.
    pub async fn copy(&mut self, text: &str) -> Result<(), String> {
        let result = tokio::time::timeout(COPY_TIMEOUT, async {
            if self.clipboard.is_none() {
                let client = PasteboardServiceClient::connect_rsd(&mut self.tunnel.adapter, &mut self.tunnel.handshake)
                    .await
                    .map_err(|e| format!("clipboard service: {e:?}"))?;
                self.clipboard = Some(client);
            }
            let Some(clipboard) = self.clipboard.as_mut() else { return Err("clipboard service: not open".into()) };
            clipboard.set_text(text, GENERAL_PASTEBOARD).await.map_err(|e| format!("copy: {e:?}"))
        })
        .await
        .unwrap_or_else(|_| Err("copy: timed out".into()));
        // The rest of the link works without the clipboard, so only that is opened again.
        if result.is_err() {
            self.clipboard = None;
        }
        result
    }

    /// What is in front, as JSON. A reader that got stuck is ended and opened again once.
    pub async fn read_page(&mut self) -> Result<String, String> {
        // An app asked while iOS puts it to sleep never answers, and the reader waits for it for good.
        if let Some(at) = self.left_at.take() {
            tokio::time::sleep_until(at + LEAVING).await;
        }
        for last_try in [false, true] {
            if self.eyes.is_none() {
                self.eyes = Some(crate::screen::Eyes::open(&mut self.tunnel, last_try).await?);
            }
            let Some(eyes) = self.eyes.as_mut() else { continue };
            match eyes.read().await {
                Ok(page) => return serde_json::to_string(&page).map_err(|e| format!("page: {e}")),
                Err(e) if last_try => return Err(format!("page: {e}")),
                Err(_) => {
                    self.eyes = None;
                    crate::screen::end_reader(&mut self.tunnel).await?;
                }
            }
        }
        Err("page: no answer".into())
    }

    pub async fn list_apps(&mut self) -> Result<String, String> {
        crate::screen::list_apps(&mut self.tunnel).await
    }

    pub async fn launch(&mut self, bundle: &str, link: Option<&str>) -> Result<(), String> {
        crate::screen::launch(&mut self.tunnel, bundle, link).await?;
        self.left_at = Some(Instant::now());
        self.sent += 1;
        Ok(())
    }

    /// The names of the services the phone offers.
    pub fn services(&self) -> Vec<String> {
        let mut names: Vec<String> = self.tunnel.handshake.services.keys().cloned().collect();
        names.sort();
        names
    }

    fn lost(&self, why: String) -> String {
        self.dead.set();
        why
    }
}

/// A finger reports its place this often while it moves.
const STEP_MS: u32 = 10;
/// Between presses of a button pressed more than once.
const PRESS_GAP: Duration = Duration::from_millis(120);
const SHOT_TIMEOUT: Duration = Duration::from_secs(10);
const COPY_TIMEOUT: Duration = Duration::from_secs(5);

/// The path with the points between its points filled in. A real screen reports a moving finger many times a
/// second, and the phone doesn't take a path of a few far-apart points for a swipe.
fn filled(points: &[(u16, u16, u32)]) -> Vec<(u16, u16, u32)> {
    let mut out: Vec<(u16, u16, u32)> = Vec::new();
    for &(x, y, at_ms) in points {
        if let Some(&(px, py, pt)) = out.last() {
            let span = at_ms.saturating_sub(pt);
            if (px, py) != (x, y) {
                for at in (STEP_MS..span).step_by(STEP_MS as usize) {
                    let t = f64::from(at) / f64::from(span);
                    let mid = |a: u16, b: u16| (f64::from(a) + (f64::from(b) - f64::from(a)) * t).round() as u16;
                    out.push((mid(px, x), mid(py, y), pt + at));
                }
            }
        }
        out.push((x, y, at_ms));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::filled;

    #[test]
    fn a_move_is_filled_in_every_ten_ms() {
        let path = filled(&[(0, 100, 0), (300, 400, 30)]);
        assert_eq!(path, vec![(0, 100, 0), (100, 200, 10), (200, 300, 20), (300, 400, 30)]);
    }

    #[test]
    fn a_hold_and_a_tap_stay_as_they_are() {
        assert_eq!(filled(&[(5, 5, 0), (5, 5, 800)]), vec![(5, 5, 0), (5, 5, 800)]);
        assert_eq!(filled(&[(5, 5, 0)]), vec![(5, 5, 0)]);
        assert!(filled(&[]).is_empty());
    }

    #[test]
    fn close_points_and_backward_times_add_nothing() {
        assert_eq!(filled(&[(0, 0, 0), (9, 9, 10), (20, 20, 5)]), vec![(0, 0, 0), (9, 9, 10), (20, 20, 5)]);
    }

    #[test]
    fn a_move_down_the_screen_keeps_its_ends() {
        let path = filled(&[(65535, 65535, 0), (0, 0, 250)]);
        assert_eq!(path.first(), Some(&(65535, 65535, 0)));
        assert_eq!(path.last(), Some(&(0, 0, 250)));
        assert_eq!(path.len(), 26);
        assert!(path.windows(2).all(|w| w[0].2 < w[1].2 && w[0].0 > w[1].0));
    }
}

#[cfg(test)]
mod port_tests {
    use super::*;

    #[tokio::test]
    async fn finds_an_open_port_among_closed_ones() {
        let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = l.local_addr().unwrap().port();
        let from = port.saturating_sub(300);
        assert!(open_ports("127.0.0.1".parse().unwrap(), from..=port).await.contains(&port));
    }

    #[tokio::test]
    async fn a_named_port_that_is_closed_says_refused() {
        let e = pair("127.0.0.1".parse().unwrap(), 1, "/nonexistent").await.err().unwrap();
        assert!(e.contains("pairing service") && e.contains("refused"), "{e}");
    }
}
