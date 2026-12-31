//! Opens a second Wayland socket, for the browser. On the usual one, any program
//! can capture the screen, or act as a keyboard and type into the root terminal.
//! The compositor hides those protocols from whoever connects through a socket
//! that is marked with the security-context protocol, as this one is.

use anyhow::{Context, Result};
use std::{
    fs,
    io::pipe,
    os::{fd::AsFd, unix::{fs::PermissionsExt, net::UnixListener}},
};
use wayland_client::{globals::{registry_queue_init, GlobalListContents}, protocol::wl_registry, Connection, Dispatch, QueueHandle};
use wayland_protocols::wp::security_context::v1::client::{
    wp_security_context_manager_v1::{self, WpSecurityContextManagerV1},
    wp_security_context_v1::{self, WpSecurityContextV1},
};

/// None of these objects sends an event we need, but the library wants a handler
/// for each.
struct State;

impl Dispatch<wl_registry::WlRegistry, GlobalListContents> for State {
    fn event(_: &mut Self, _: &wl_registry::WlRegistry, _: wl_registry::Event, _: &GlobalListContents, _: &Connection, _: &QueueHandle<Self>) {}
}
impl Dispatch<WpSecurityContextManagerV1, ()> for State {
    fn event(_: &mut Self, _: &WpSecurityContextManagerV1, _: wp_security_context_manager_v1::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {}
}
impl Dispatch<WpSecurityContextV1, ()> for State {
    fn event(_: &mut Self, _: &WpSecurityContextV1, _: wp_security_context_v1::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {}
}

fn main() -> Result<()> {
    let path = std::env::args().nth(1).context("usage: mistral-wl-sandbox SOCKET")?;
    let conn = Connection::connect_to_env()?;
    let (globals, mut queue) = registry_queue_init::<State>(&conn)?;
    let qh = queue.handle();
    let manager: WpSecurityContextManagerV1 = globals.bind(&qh, 1..=1, ()).context("compositor lacks security-context")?;

    let _ = fs::remove_file(&path);
    let listener = UnixListener::bind(&path)?;
    // The directory is already restricted to the browser's group.
    fs::set_permissions(&path, fs::Permissions::from_mode(0o660))?;
    let (_keep_open, close_fd) = pipe()?;
    let ctx = manager.create_listener(listener.as_fd(), close_fd.as_fd(), &qh, ());
    ctx.set_sandbox_engine("org.mistral".into());
    ctx.set_app_id("mistral-web".into());
    ctx.commit();
    queue.roundtrip(&mut State)?;
    // The compositor closes the socket when `_keep_open` does, so stay.
    loop {
        queue.blocking_dispatch(&mut State)?;
    }
}
