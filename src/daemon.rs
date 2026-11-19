//! Daemon - manages iroh endpoint, peers, and tunnels.

use crate::core::invite::{Handle, Invite};
use crate::core::session::Session;
use crate::enroll::Pins;
use crate::network::Network;
use crate::peer::PeerManager;
use crate::ports::PortStore;
use crate::protocol::{Accepted, GrantInfo, ListInfo, Request, Response, ALPN, VERSION};
use crate::surface::SurfaceStore;
#[cfg(windows)]
use crate::uds::{UnixListener, UnixStream};
use anyhow::{anyhow, Context, Result};
use iroh::protocol::{AcceptError, ProtocolHandler, Router};
use iroh::{Endpoint, EndpointId, SecretKey};
use std::net::IpAddr;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
#[cfg(unix)]
use tokio::net::{UnixListener, UnixStream};
use tokio::sync::Notify;
use tracing::{error, info, warn};

/// One permit. `pai_sho_stop` stores it, and `run` waits on it beside the
/// process signals. A stop that arrives before `run` reaches the wait still
/// lands, because `notify_one` keeps the permit.
static SHUTDOWN: Notify = Notify::const_new();

pub fn request_shutdown() {
    SHUTDOWN.notify_one();
}

pub struct Daemon {
    /// The iroh endpoint
    endpoint: Endpoint,
    /// Admission and access decisions. Pure; see src/core/session.rs.
    session: Arc<std::sync::Mutex<Session>>,
    /// Connected peers
    peers: Arc<PeerManager>,
}

/// Where a daemon you start yourself keeps its state, the key and the socket:
/// $XDG_STATE_HOME/pai-sho (~/.local/state/pai-sho).
#[cfg(unix)]
pub fn state_dir() -> PathBuf {
    let base = std::env::var_os("XDG_STATE_HOME")
        .map(PathBuf::from)
        .or_else(|| {
            std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".local").join("state"))
        })
        .unwrap_or_else(|| PathBuf::from("."));
    base.join("pai-sho")
}

/// On Windows, %LOCALAPPDATA%\pai-sho, the per-user counterpart of
/// ~/.local/state.
#[cfg(windows)]
pub fn state_dir() -> PathBuf {
    std::env::var_os("LOCALAPPDATA")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."))
        .join("pai-sho")
}

fn default_key_path() -> PathBuf {
    state_dir().join("key")
}

/// The socket a daemon you start yourself listens on: next to its key.
pub fn default_socket_path() -> PathBuf {
    state_dir().join("pai-sho.sock")
}

/// Load the secret key from `path`, or generate one and persist it there.
/// The key file is 32 raw bytes, created with mode 0600.
fn load_or_create_key(path: &Path) -> Result<SecretKey> {
    if path.exists() {
        let bytes = std::fs::read(path)
            .with_context(|| format!("failed to read key file {}", path.display()))?;
        let bytes: [u8; 32] = bytes
            .as_slice()
            .try_into()
            .map_err(|_| anyhow!("key file {} is not 32 bytes", path.display()))?;
        return Ok(SecretKey::from_bytes(&bytes));
    }

    let key = SecretKey::generate();

    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)
            .with_context(|| format!("failed to create {}", parent.display()))?;
    }

    let mut opts = std::fs::OpenOptions::new();
    opts.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.mode(0o600);
    }
    use std::io::Write;
    let mut file = opts
        .open(path)
        .with_context(|| format!("failed to create key file {}", path.display()))?;
    file.write_all(&key.to_bytes())
        .with_context(|| format!("failed to write key file {}", path.display()))?;

    info!("generated new key at {}", path.display());
    Ok(key)
}

impl Daemon {
    /// Build a daemon on a production endpoint: the n0 preset, which uses
    /// public relays and n0 DNS discovery. With `localhost_only`, every peer's
    /// ports bind at 127.0.0.1 and no address is added to the loopback
    /// interface, which an app in the macOS or iOS sandbox cannot do.
    pub async fn new(
        host: IpAddr,
        key_path: &Path,
        network: crate::network::Network,
        name: Option<String>,
        localhost_only: bool,
    ) -> Result<Arc<Self>> {
        let secret_key = load_or_create_key(key_path)?;

        let endpoint = Endpoint::builder(iroh::endpoint::presets::N0)
            .secret_key(secret_key)
            .alpns(vec![ALPN.to_vec()])
            .bind()
            .await
            .context("failed to create iroh endpoint")?;

        Self::with_endpoint(endpoint, host, key_path, network, name, localhost_only).await
    }

    /// Build a daemon on an endpoint the caller already bound. Tests use this
    /// to supply a loopback endpoint with relays disabled, so no code path
    /// reaches the network. `state_prefix` is where pins, surfaces and ports
    /// are persisted: `<prefix>.peers.json`, `<prefix>.surfaces.json` and
    /// `<prefix>.ports.json`.
    pub async fn with_endpoint(
        endpoint: Endpoint,
        host: IpAddr,
        state_prefix: &Path,
        network: crate::network::Network,
        name: Option<String>,
        localhost_only: bool,
    ) -> Result<Arc<Self>> {
        Self::assemble(endpoint, host, state_prefix, network, name, localhost_only).await
    }

    /// A test daemon that binds every peer at 127.0.0.1, as on iOS, from the
    /// start: a peer it dials on load binds there too.
    #[cfg(test)]
    pub async fn with_endpoint_at_localhost(
        endpoint: Endpoint,
        host: IpAddr,
        state_prefix: &Path,
    ) -> Result<Arc<Self>> {
        Self::assemble(
            endpoint,
            host,
            state_prefix,
            crate::network::Network::Loopback,
            None,
            true,
        )
        .await
    }

    async fn assemble(
        endpoint: Endpoint,
        host: IpAddr,
        state_prefix: &Path,
        network: crate::network::Network,
        name: Option<String>,
        localhost_only: bool,
    ) -> Result<Arc<Self>> {
        let key_path = state_prefix;
        let session = Arc::new(std::sync::Mutex::new(Session::new()));

        // Pins, grants, surfaces and ports live next to the key:
        // <key>.peers.json, <key>.grants.json, <key>.surfaces.json,
        // <key>.ports.json
        let pins = Pins::new(PathBuf::from(format!("{}.peers.json", key_path.display())));
        let grants = crate::grant_store::GrantStore::new(PathBuf::from(format!(
            "{}.grants.json",
            key_path.display()
        )));
        session.lock().unwrap().restore_grants(grants.load()?);
        let surfaces = SurfaceStore::new(PathBuf::from(format!(
            "{}.surfaces.json",
            key_path.display()
        )));
        let ports = PortStore::new(PathBuf::from(format!("{}.ports.json", key_path.display())));
        let pinned = pins.load()?;

        let daemon = Arc::new(Self {
            peers: Arc::new(PeerManager::new(
                endpoint.clone(),
                host,
                session.clone(),
                pins,
                grants,
                surfaces,
                ports,
                network,
                name,
                localhost_only,
            )),
            endpoint,
            session,
        });

        for pin in pinned {
            let loaded = if pin.dial {
                daemon.peers.add_dialed_pin(&pin.key, pin.label.as_deref())
            } else {
                daemon.peers.add_pinned(&pin.key, pin.label.as_deref())
            };
            if let Err(e) = loaded {
                error!("failed to load pinned peer {}: {}", pin.key, e);
            }
        }

        // Restore projected surfaces onto the pinned peers just loaded.
        daemon.peers.restore_surfaces().await;

        Ok(daemon)
    }

    /// Accept peer connections via iroh's Router: it runs the accept loop,
    /// routes the ALPN to the peer manager, and drains in-flight connections on
    /// shutdown.
    pub fn spawn_router(&self) -> Router {
        Router::builder(self.endpoint.clone())
            .accept(
                ALPN,
                PaiShoProtocol {
                    peers: self.peers.clone(),
                },
            )
            .spawn()
    }

    #[cfg(test)]
    pub fn endpoint(&self) -> &Endpoint {
        &self.endpoint
    }

    #[cfg(test)]
    pub fn peers(&self) -> &Arc<PeerManager> {
        &self.peers
    }

    pub fn ticket(&self) -> String {
        // TODO: proper ticket serialization
        self.endpoint.id().to_string()
    }

    /// Extend an invitation. Addressed to a key, it authorizes that key when
    /// it dials in and nothing secret is created. Unaddressed, it mints a
    /// one-time code and returns the invitation to hand over.
    async fn invite(
        &self,
        key: Option<String>,
        name: Option<String>,
        expose: Vec<u16>,
    ) -> Response {
        match key {
            // Addressed to a key we already have: pin it, and grant straight
            // away rather than deferring to a claim that will never happen.
            Some(key) => {
                if let Err(e) = self.peers.pin_peer(&key, name.as_deref()) {
                    return Response::Error(e.to_string());
                }
                let grantee: EndpointId = match key.parse() {
                    Ok(k) => k,
                    Err(e) => return Response::Error(format!("invalid key: {}", e)),
                };
                for port in expose {
                    if let Err(e) = self.expose(port, &[grantee]).await {
                        return Response::Error(e.to_string());
                    }
                }
                Response::Ok
            }
            None => {
                let code = self.session.lock().unwrap().mint_token(name, expose);
                Response::Invite(
                    Invite {
                        key: self.endpoint.id(),
                        code,
                    }
                    .to_string(),
                )
            }
        }
    }

    /// Take up an invitation, or reach a peer known by key. Either way we dial
    /// and the peer becomes ours; an invitation also carries the code to
    /// present.
    async fn accept(
        &self,
        handle: &str,
        name: Option<String>,
        wait: bool,
    ) -> Result<Option<Accepted>> {
        let handle: Handle = handle.parse()?;
        if !wait {
            self.peers
                .add_peer(handle.key(), name, handle.code())
                .await?;
            return Ok(None);
        }
        let accepted = self
            .peers
            .accept(handle.key(), name, handle.code(), ACCEPT_WAIT)
            .await?;
        Ok(Some(accepted))
    }

    /// Grant `port` to each peer in `to` and re-announce
    pub async fn expose(&self, port: u16, to: &[EndpointId]) -> Result<()> {
        self.session.lock().unwrap().expose(port, to);
        self.peers.save_grants();
        self.peers.broadcast_grants().await;
        info!("exposed port {} to {} peer(s)", port, to.len());
        Ok(())
    }

    /// Revoke grants for `port` (all of them, or just `to`) and re-announce
    pub async fn unexpose(&self, port: u16, to: Option<EndpointId>) -> Result<()> {
        self.session.lock().unwrap().unexpose(port, to);
        self.peers.save_grants();
        self.peers.broadcast_grants().await;
        info!("unexposed port {}", port);
        Ok(())
    }

    pub async fn list(&self) -> ListInfo {
        let (i_expose, all_grants) = {
            let session = self.session.lock().unwrap();
            (session.granted_ports(), session.all_grants())
        };
        ListInfo {
            me: self.endpoint.id().to_string(),
            cli: String::new(),
            daemon: VERSION.to_string(),
            peers: self.peers.list().await,
            i_expose,
            grants: all_grants
                .into_iter()
                .map(|(port, to)| GrantInfo {
                    port,
                    to: to.to_string(),
                })
                .collect(),
            refused: self.peers.refused(),
        }
    }

    /// Handle a request from the CLI client
    pub async fn handle_request(self: &Arc<Self>, request: Request) -> Response {
        match request {
            Request::Invite { key, name, expose } => self.invite(key, name, expose).await,
            Request::Accept { handle, name, wait } => {
                match self.accept(&handle, name, wait).await {
                    Ok(None) => Response::Ok,
                    Ok(Some(accepted)) => Response::Accepted(accepted),
                    Err(e) => Response::Error(e.to_string()),
                }
            }
            Request::Forget { peer } => match self.peers.remove_peer(&peer).await {
                Ok(()) => Response::Ok,
                Err(e) => Response::Error(e.to_string()),
            },
            Request::Rename { peer, name } => match self.peers.rename_peer(&peer, name).await {
                Ok(()) => Response::Ok,
                Err(e) => Response::Error(e.to_string()),
            },
            Request::Expose { port, to, all } => {
                // A grant always names its grantees. --all names every peer
                // known at this moment; it is not a standing rule.
                let grantees: Result<Vec<EndpointId>> = if all {
                    let ids = self.session.lock().unwrap().peer_keys();
                    if ids.is_empty() {
                        Err(anyhow!("no peers to grant to"))
                    } else {
                        Ok(ids)
                    }
                } else {
                    let session = self.session.lock().unwrap();
                    to.iter().map(|r| session.resolve_grantee(r)).collect()
                };
                match grantees {
                    Ok(grantees) => match self.expose(port, &grantees).await {
                        Ok(()) => Response::Ok,
                        Err(e) => Response::Error(e.to_string()),
                    },
                    Err(e) => Response::Error(e.to_string()),
                }
            }
            Request::Unexpose { port, to } => {
                let grantee: Result<Option<EndpointId>> = to
                    .map(|r| self.session.lock().unwrap().resolve_grantee(&r))
                    .transpose();
                match grantee {
                    Ok(grantee) => match self.unexpose(port, grantee).await {
                        Ok(()) => Response::Ok,
                        Err(e) => Response::Error(e.to_string()),
                    },
                    Err(e) => Response::Error(e.to_string()),
                }
            }
            Request::List => Response::List(self.list().await),
            Request::Key => Response::Key(self.endpoint.id().to_string()),
            Request::Project { peer, ip, name } => {
                let ip = match ip.map(|s| s.parse()).transpose() {
                    Ok(ip) => ip,
                    Err(_) => return Response::Error("invalid --ip address".to_string()),
                };
                match self.peers.project(&peer, ip, name).await {
                    Ok(()) => Response::Ok,
                    Err(e) => Response::Error(e.to_string()),
                }
            }
            Request::Unproject { peer } => match self.peers.unproject(&peer).await {
                Ok(()) => Response::Ok,
                Err(e) => Response::Error(e.to_string()),
            },
            Request::Sleep => {
                self.peers.sleep().await;
                Response::Ok
            }
        }
    }
}

/// Run the daemon
/// Routes incoming pai-sho connections to the peer manager. Handed to iroh's
/// `Router`, which runs the accept loop and drains connections on shutdown.
/// `handle_connection` installs the connection into its `Peer` and returns; the
/// peer's own loop drives it, and iroh keeps the connection alive because that
/// stored clone outlives this handler's copy.
#[derive(Clone)]
struct PaiShoProtocol {
    peers: Arc<PeerManager>,
}

impl std::fmt::Debug for PaiShoProtocol {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("PaiShoProtocol")
    }
}

impl ProtocolHandler for PaiShoProtocol {
    async fn accept(&self, conn: iroh::endpoint::Connection) -> Result<(), AcceptError> {
        if let Err(e) = self.peers.handle_connection(conn).await {
            warn!("error handling incoming connection: {}", e);
        }
        Ok(())
    }
}

/// The TUN backend's reserved resolver address (answers `.pai-sho` on :53 in-stack).
/// How long `accept` waits for the peer to let it in or refuse it. One dial
/// gets 15 seconds (ADR 0008), and a peer we already reach answers at once.
const ACCEPT_WAIT: std::time::Duration = std::time::Duration::from_secs(15);

const TUN_RESOLVER_IP: std::net::Ipv4Addr = std::net::Ipv4Addr::new(10, 99, 0, 53);

#[allow(clippy::too_many_arguments)]
/// Chown the control socket to `user`, so a root daemon can hand it to the
/// logged-in user. Resolves the username to uid/gid via getpwnam.
#[cfg(unix)]
fn set_socket_owner(path: &Path, user: &str) -> Result<()> {
    use std::ffi::CString;
    use std::os::unix::ffi::OsStrExt;
    let cuser = CString::new(user).context("invalid --socket-owner")?;
    let pw = unsafe { libc::getpwnam(cuser.as_ptr()) };
    anyhow::ensure!(!pw.is_null(), "unknown --socket-owner user: {}", user);
    let (uid, gid) = unsafe { ((*pw).pw_uid, (*pw).pw_gid) };
    let cpath = CString::new(path.as_os_str().as_bytes()).context("bad socket path")?;
    let r = unsafe { libc::chown(cpath.as_ptr(), uid, gid) };
    anyhow::ensure!(
        r == 0,
        "chown {:?} to {}: {}",
        path,
        user,
        std::io::Error::last_os_error()
    );
    Ok(())
}

/// Chmod the control socket to an octal `mode` string (e.g. "660").
#[cfg(unix)]
fn set_socket_mode(path: &Path, mode: &str) -> Result<()> {
    use std::os::unix::fs::PermissionsExt;
    let m = u32::from_str_radix(mode, 8)
        .with_context(|| format!("invalid --socket-mode (octal): {}", mode))?;
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(m))
        .with_context(|| format!("chmod {:?}", path))?;
    Ok(())
}

#[cfg(not(unix))]
fn set_socket_owner(_path: &Path, _user: &str) -> Result<()> {
    anyhow::bail!("--socket-owner is not supported on Windows")
}

#[cfg(not(unix))]
fn set_socket_mode(_path: &Path, _mode: &str) -> Result<()> {
    anyhow::bail!("--socket-mode is not supported on Windows")
}

#[allow(clippy::too_many_arguments)]
pub async fn run(
    host: IpAddr,
    socket_path: &Path,
    accept: Vec<String>,
    ports: Vec<u16>,
    key_path: Option<PathBuf>,
    resolver: Option<std::net::SocketAddr>,
    tun: Option<String>,
    socket_owner: Option<String>,
    socket_mode: Option<String>,
    name: Option<String>,
    localhost_only: bool,
) -> Result<()> {
    // The TUN backend reads a unix tun device. Say so up front rather than
    // starting without it.
    #[cfg(not(unix))]
    if let Some(dev) = &tun {
        anyhow::bail!("--tun {dev}: the tun backend is not available on Windows");
    }

    // Clean up old socket
    let _ = std::fs::remove_file(socket_path);
    if let Some(dir) = socket_path.parent() {
        std::fs::create_dir_all(dir)
            .with_context(|| format!("failed to create {}", dir.display()))?;
    }

    // Bring up the TUN owned-network backend if requested. Its stream of
    // accepted connections is spliced onto peer tunnels below.
    let (network, accepts) = match &tun {
        Some(dev) => match Network::tun(dev, TUN_RESOLVER_IP) {
            Ok((network, accepts)) => {
                info!(
                    "tun backend up on {} (resolver {}:53)",
                    dev, TUN_RESOLVER_IP
                );
                (network, Some(accepts))
            }
            Err(e) => {
                error!("tun backend failed on {}: {}", dev, e);
                (Network::Loopback, None)
            }
        },
        None => (Network::Loopback, None),
    };

    // Self-name: <name>.pai-sho resolves to where our own services are (the
    // --host forward address), so local traffic uses the same origin peers do
    // (CORS). The tun network's in-stack resolver reads the name map
    // directly; in loopback mode PeerManager::resolve_name handles it.
    if let Some(n) = &name {
        network.name(host, n);
    }

    let key_path = key_path.unwrap_or_else(default_key_path);
    let daemon = Daemon::new(host, &key_path, network, name, localhost_only).await?;

    println!("Ticket: {}", daemon.ticket());
    info!("daemon started, host={}, key={}", host, key_path.display());

    // Splice the tun network's accepted connections onto peer tunnels.
    if let Some(accepts) = accepts {
        let peers = daemon.peers.clone();
        tokio::spawn(async move { peers.run_accepts(accepts).await });
    }

    // Serve the loopback owned resolver, if requested (independent of --tun,
    // which serves its own resolver in-stack).
    if let Some(listen) = resolver {
        let peers = daemon.peers.clone();
        tokio::spawn(async move {
            if let Err(e) = crate::resolver::run(listen, peers).await {
                error!("resolver stopped: {}", e);
            }
        });
    }

    // Whatever --accept named, as keys. An invitation carries the code too.
    let handles: Vec<Handle> = accept
        .iter()
        .filter_map(|h| match h.parse::<Handle>() {
            Ok(handle) => Some(handle),
            Err(e) => {
                error!("ignoring --accept {}: {}", h, e);
                None
            }
        })
        .collect();

    // -e ports are granted to the --accept peers, and to no one else.
    let grantees: Vec<EndpointId> = handles.iter().map(|h| h.key()).collect();
    if !ports.is_empty() && grantees.is_empty() {
        warn!("-e given without --accept: ports are granted to no one; use expose --to");
    }
    for &port in &ports {
        daemon.expose(port, &grantees).await?;
    }

    for handle in &handles {
        let key = handle.key();
        match daemon.peers.add_peer(key, None, handle.code()).await {
            Ok(()) => info!("accepted {}", key),
            Err(e) => error!("failed to accept {}: {}", key, e),
        }
    }

    if !handles.is_empty() {
        daemon.peers.broadcast_grants().await;
    }

    let router = daemon.spawn_router();

    // Listen for CLI commands on Unix socket
    let listener = UnixListener::bind(socket_path).context("failed to bind Unix socket")?;

    // Set socket ownership/mode before the accept loop starts, so a root daemon
    // (launchd) can hand the socket to the logged-in user with no window where
    // the socket is accept-ready but still root-owned. No poll, no race.
    if let Some(owner) = &socket_owner {
        set_socket_owner(socket_path, owner)?;
        info!("socket {:?} owned by {}", socket_path, owner);
    }
    if let Some(mode) = &socket_mode {
        set_socket_mode(socket_path, mode)?;
        info!("socket {:?} mode {}", socket_path, mode);
    }

    info!("listening on {:?}", socket_path);

    // Serve CLI commands until asked to stop. Racing the accept loop against a
    // shutdown signal lets a supervisor (launchd, brew services) stop the daemon
    // cleanly; on exit the TUN fd closes and the kernel removes the utun and its
    // route. See cablehead/xs#150, cablehead/http-nu#53.
    let socket_loop = async {
        loop {
            let (stream, _) = listener.accept().await?;
            let daemon = daemon.clone();
            tokio::spawn(async move {
                if let Err(e) = handle_client(stream, daemon).await {
                    error!("client error: {}", e);
                }
            });
        }
        #[allow(unreachable_code)]
        Ok::<(), anyhow::Error>(())
    };

    tokio::select! {
        r = socket_loop => r?,
        _ = shutdown_signal() => info!("shutdown signal received, stopping"),
    }

    // Drain in-flight connections before exit.
    router.shutdown().await.ok();
    Ok(())
}

/// Resolve when the process is asked to terminate. Handles both SIGINT (Ctrl-C)
/// and SIGTERM: supervisors (launchd, brew services, systemd) send SIGTERM, so
/// a daemon that traps only SIGINT is hard-killed and skips orderly shutdown.
/// Modeled on cablehead/xs#150 and cablehead/http-nu#53.
#[cfg(unix)]
async fn shutdown_signal() {
    use tokio::signal::unix::{signal, SignalKind};
    let mut sigterm = signal(SignalKind::terminate()).expect("install SIGTERM handler");
    tokio::select! {
        _ = tokio::signal::ctrl_c() => {}
        _ = sigterm.recv() => {}
        _ = SHUTDOWN.notified() => {}
    }
}

#[cfg(not(unix))]
async fn shutdown_signal() {
    tokio::select! {
        _ = tokio::signal::ctrl_c() => {}
        _ = SHUTDOWN.notified() => {}
    }
}

pub(crate) async fn handle_client(stream: UnixStream, daemon: Arc<Daemon>) -> Result<()> {
    let (reader, mut writer) = tokio::io::split(stream);
    let mut reader = BufReader::new(reader);
    let mut line = String::new();

    reader.read_line(&mut line).await?;
    let request: Request = serde_json::from_str(&line)?;

    let response = daemon.handle_request(request).await;
    let response_json = serde_json::to_string(&response)?;

    writer.write_all(response_json.as_bytes()).await?;
    writer.write_all(b"\n").await?;

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn key_persists_across_loads() {
        let dir = std::env::temp_dir().join(format!("pai-sho-key-test-{}", std::process::id()));
        let path = dir.join("key");

        let first = load_or_create_key(&path).unwrap();
        let second = load_or_create_key(&path).unwrap();
        assert_eq!(first.to_bytes(), second.to_bytes());

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(&path).unwrap().permissions().mode();
            assert_eq!(mode & 0o777, 0o600);
        }

        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn rejects_malformed_key_file() {
        let dir = std::env::temp_dir().join(format!("pai-sho-badkey-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("key");
        std::fs::write(&path, b"too short").unwrap();

        assert!(load_or_create_key(&path).is_err());

        std::fs::remove_dir_all(&dir).unwrap();
    }
}
