//! One small WebKit window with two unrelated jobs:
//!
//!   mistral-view ui DIR SOCKET GROUND LOGO   the boot menu: its own files and a way
//!                                            to reach mistrald, but no network
//!   mistral-view web THEME                   the browser: the network, but no way
//!                                            to reach mistrald
//!
//! They run as different users and share no state.

use gtk4::{gdk, gio, glib, prelude::*};
use std::{
    cell::Cell,
    io::{BufRead, BufReader, Write},
    os::unix::net::UnixStream,
    path::{Path, PathBuf},
    rc::Rc,
    time::Duration,
};
use webkit6::{prelude::*, HardwareAccelerationPolicy, LoadEvent, NavigationPolicyDecision, NetworkSession, PolicyDecisionType, Settings, URISchemeRequest, URISchemeResponse, UserContentManager, WebContext, WebView};

/// A second barrier behind the socket filter: even a component with a mistake in
/// it can load nothing from outside, and send nothing there.
const CSP: &str = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; \
                   img-src 'self' data:; font-src 'self'; base-uri 'none'; form-action 'none'";

fn main() -> glib::ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    if gtk4::init().is_err() {
        eprintln!("no display");
        return glib::ExitCode::FAILURE;
    }
    let main_loop = glib::MainLoop::new(None, false);
    let window = match args[..] {
        ["ui", dir, socket, ground, logo] => {
            glib::set_prgname(Some("mistral-ui"));
            ui(PathBuf::from(dir), PathBuf::from(socket), ground, logo)
        }
        ["web", theme] => {
            glib::set_prgname(Some("mistral-web"));
            look(theme);
            web()
        }
        _ => {
            eprintln!("usage: mistral-view ui DIR SOCKET GROUND LOGO | web THEME");
            return glib::ExitCode::FAILURE;
        }
    };
    let l = main_loop.clone();
    window.connect_destroy(move |_| l.quit());
    window.present();
    main_loop.run();
    glib::ExitCode::SUCCESS
}

/// Decided at startup by nix/image/graphics.nix.
fn on_gpu() -> bool {
    std::env::var_os("MISTRAL_GPU").is_some_and(|v| v == "1")
}

fn settings() -> Settings {
    let s = Settings::new();
    s.set_hardware_acceleration_policy(if on_gpu() { HardwareAccelerationPolicy::Always } else { HardwareAccelerationPolicy::Never });
    s.set_enable_webgl(false);
    s.set_enable_webrtc(false);
    s.set_enable_media_stream(false);
    // A page that could fill the screen could imitate the boot menu.
    s.set_enable_fullscreen(false);
    s.set_enable_developer_extras(false);
    s.set_enable_back_forward_navigation_gestures(false);
    // Its voices are left out of the image; see nix/image/trim.nix.
    if let Some(all) = Settings::all_features() {
        for f in (0..all.length()).filter_map(|i| all.get(i)) {
            if f.identifier().is_some_and(|n| n == "SpeechSynthesisAPIEnabled") {
                s.set_feature_enabled(&f, false);
            }
        }
    }
    s
}

// ---- boot menu -------------------------------------------------------------

/// The page takes a moment to load and draw. Until it says that it is complete,
/// `logo` covers it, on `ground`, the theme's background.
fn ui(dir: PathBuf, socket: PathBuf, ground: &str, logo: &str) -> gtk4::Window {
    let provider = gtk4::CssProvider::new();
    provider.load_from_string(&format!("window, .cover {{ background: {ground}; }}"));
    gtk4::style_context_add_provider_for_display(&gdk::Display::default().expect("a display"), &provider, gtk4::STYLE_PROVIDER_PRIORITY_APPLICATION);
    let context = WebContext::new();
    context.register_uri_scheme("mistral", move |req| serve(&dir, req));
    if let Some(m) = context.security_manager() {
        m.register_uri_scheme_as_secure("mistral");
    }

    let cover = cover(logo);
    let covered = cover.clone();
    let content = UserContentManager::new();
    content.register_script_message_handler_with_reply("mistral", None);
    content.connect_script_message_with_reply_received(Some("mistral"), move |_, value, reply| {
        let socket = socket.clone();
        let request = value.to_str().to_string();
        let reply = reply.clone();
        let ctx = value.context();
        if request == "shown" {
            eprintln!("the menu can be seen");
            uncover(&covered);
            if let Some(ctx) = ctx {
                reply.return_value(&javascriptcore6::Value::new_undefined(&ctx));
            }
            return true;
        }
        glib::spawn_future_local(async move {
            // Unlocking takes a while; keep the interface drawing meanwhile.
            let answer = gio::spawn_blocking(move || ask(&socket, &request)).await;
            match (answer, ctx) {
                (Ok(Ok(line)), Some(ctx)) => reply.return_value(&javascriptcore6::Value::new_string(&ctx, Some(&line))),
                (Ok(Err(e)), _) => reply.return_error_message(&e.to_string()),
                _ => reply.return_error_message("internal error"),
            }
        });
        true
    });

    let view = WebView::builder()
        .web_context(&context)
        .network_session(&NetworkSession::new_ephemeral())
        .user_content_manager(&content)
        .settings(&settings())
        .build();
    view.set_background_color(&ground.parse().unwrap_or(gdk::RGBA::BLACK));
    view.connect_context_menu(|_, _, _| true);
    view.connect_decide_policy(|_, decision, kind| {
        if kind == PolicyDecisionType::Response {
            return false;
        }
        let inside = decision
            .downcast_ref::<NavigationPolicyDecision>()
            .and_then(|d| d.navigation_action())
            .and_then(|a| a.request())
            .and_then(|r| r.uri())
            .is_some_and(|u| u.starts_with("mistral://app/"));
        if !inside {
            decision.ignore();
        }
        !inside
    });
    let page = if on_gpu() { "mistral://app/index.html?gpu" } else { "mistral://app/index.html" };
    view.connect_web_process_terminated(move |v, _| {
        if on_gpu() {
            // Perhaps the graphics driver's fault. nix/image/session.nix notices, and
            // starts the session again on the processor.
            std::process::exit(1);
        }
        v.load_uri(page)
    });
    view.load_uri(page);
    // If the page never says that it is complete, whatever it shows is still better
    // than a logo that stays.
    let late = cover.clone();
    glib::timeout_add_local_once(Duration::from_secs(10), move || uncover(&late));
    let both = gtk4::Overlay::new();
    both.set_child(Some(&view));
    both.add_overlay(&cover);
    view.grab_focus();
    window(&both, "Mistral")
}

/// The logo exactly where the compositor had it, and as large, so that the change
/// from one to the other cannot be seen. Hence the division: GTK scales, and the
/// logo has to stay a pixel for a pixel.
fn cover(logo: &str) -> gtk4::Box {
    let scale: f64 = std::env::var("MISTRAL_SCALE").ok().and_then(|s| s.parse().ok()).unwrap_or(1.0);
    let cover = gtk4::Box::new(gtk4::Orientation::Horizontal, 0);
    cover.add_css_class("cover");
    if let Ok(picture) = gdk::Texture::from_filename(logo) {
        let size = |pixels: i32| (f64::from(pixels) / scale).round() as i32;
        let image = gtk4::Picture::for_paintable(&picture);
        image.set_can_shrink(true);
        image.set_size_request(size(picture.width()), size(picture.height()));
        image.set_halign(gtk4::Align::Center);
        image.set_valign(gtk4::Align::Center);
        image.set_hexpand(true);
        cover.append(&image);
    }
    cover
}

/// Fades the logo out. Without a graphics card it just goes: the processor would
/// be too slow for a fade.
fn uncover(cover: &gtk4::Box) {
    if !on_gpu() {
        return cover.set_visible(false);
    }
    let began = std::time::Instant::now();
    cover.set_can_target(false);
    cover.add_tick_callback(move |cover, _| {
        let left = 1.0 - began.elapsed().as_secs_f64() / 0.12;
        cover.set_opacity(left.max(0.0));
        if left > 0.0 {
            return glib::ControlFlow::Continue;
        }
        cover.set_visible(false);
        glib::ControlFlow::Break
    });
}

fn serve(dir: &Path, req: &URISchemeRequest) {
    let path = req.path().map(|p| p.to_string()).unwrap_or_default();
    let name = path.trim_start_matches('/');
    let safe = !name.is_empty() && name.split('/').all(|c| !c.is_empty() && !c.starts_with('.'));
    let mime = match name.rsplit('.').next() {
        Some("html") => "text/html",
        Some("js") => "text/javascript",
        Some("css") => "text/css",
        Some("woff2") => "font/woff2",
        Some("svg") => "image/svg+xml",
        _ => "application/octet-stream",
    };
    match safe.then(|| std::fs::read(dir.join(name))) {
        Some(Ok(data)) => {
            let len = data.len() as i64;
            let stream = gio::MemoryInputStream::from_bytes(&glib::Bytes::from_owned(data));
            let res = URISchemeResponse::new(&stream, len);
            res.set_content_type(mime);
            let headers = soup::MessageHeaders::new(soup::MessageHeadersType::Response);
            headers.append("Content-Security-Policy", CSP);
            headers.append("Access-Control-Allow-Origin", "mistral://app");
            res.set_http_headers(headers);
            req.finish_with_response(&res);
        }
        _ => req.finish_error(&mut glib::Error::new(gio::IOErrorEnum::NotFound, "not found")),
    }
}

fn ask(socket: &Path, request: &str) -> std::io::Result<String> {
    let mut s = UnixStream::connect(socket)?;
    // A line is a request, so one from the page must not become two.
    s.write_all(request.replace('\n', " ").as_bytes())?;
    s.write_all(b"\n")?;
    let mut line = String::new();
    BufReader::new(s).read_line(&mut line)?;
    Ok(line)
}

// ---- browser ------------------------------------------------------

/// The colours and font of the menu's theme, for the browser's own buttons.
fn look(theme: &str) {
    // The same colours as in ui/src/evangelion/styles and ui/src/themes. GTK cannot
    // read those files.
    let [ground, ink, accent, line, font] = match theme {
        "modern" => ["#09090b", "#fafafa", "#d5b465", "rgba(255,255,255,0.15)", "16px \"Barlow Condensed\""],
        "mono" => ["#0a0a0a", "#ffffff", "#e9e9e9", "rgba(255,255,255,0.16)", "16px \"Barlow Condensed\""],
        "red" => ["#060204", "#f6e6e4", "#d0596d", "rgba(125,17,40,0.8)", "16px \"Barlow Condensed\""],
        "glass" => ["#e6f0f7", "#0b2233", "#0b2233", "rgba(11,34,51,0.2)", "14px Geist"],
        "noir" => ["#000000", "#efece4", "#efece4", "#6b6961", "bold 15px \"Courier Prime\""],
        "arles" => ["#0b1839", "#fdf6dc", "#f9c62f", "#4668b4", "17px \"Alegreya Sans\""],
        _ => ["#060405", "#f4e8dc", "#f08724", "rgba(240,135,36,0.5)", "16px \"Barlow Condensed\""],
    };
    let plate = if theme == "glass" { "#ffffff" } else { "#000000" };
    let css = format!(
        "@define-color plate {plate}; @define-color ground {ground}; @define-color on_accent {ground}; @define-color ink {ink}; @define-color accent {accent}; \
         @define-color line {line}; @define-color faint alpha({ink}, 0.62); window {{ font: {font}, sans-serif; }}\n{}",
        include_str!("browser.css")
    );
    let provider = gtk4::CssProvider::new();
    provider.connect_parsing_error(|_, at, e| eprintln!("browser.css: {}: {e}", at.start_location().lines() + 1));
    provider.load_from_string(&css);
    let display = gdk::Display::default().expect("a display");
    gtk4::style_context_add_provider_for_display(&display, &provider, gtk4::STYLE_PROVIDER_PRIORITY_APPLICATION);
    // Also tells web pages to use their dark version, if they have one.
    if let Some(s) = gtk4::Settings::default() {
        s.set_gtk_application_prefer_dark_theme(theme != "glass");
    }
}

fn web() -> gtk4::Window {
    let session = NetworkSession::new_ephemeral();
    session.connect_download_started(|_, d| d.cancel());
    let view = WebView::builder().network_session(&session).settings(&settings()).build();
    view.connect_create(|v, _| {
        // Sign-in popups need a real window that shares the session.
        let popup = WebView::builder().related_view(v).settings(&settings()).build();
        let (win, _) = browser_window(&popup);
        popup.connect_ready_to_show(move |_| win.present());
        Some(popup.upcast())
    });
    // Starts empty, ready for an address, and black. Pages without a background
    // of their own expect white: their text is black.
    view.set_background_color(&gdk::RGBA::BLACK);
    view.connect_load_changed(|v, event| {
        if event == LoadEvent::Committed {
            v.set_background_color(&gdk::RGBA::WHITE);
        }
    });
    let (win, address) = browser_window(&view);
    address.grab_focus();
    win
}

fn browser_window(view: &WebView) -> (gtk4::Window, gtk4::Entry) {
    let bar = gtk4::Box::new(gtk4::Orientation::Horizontal, 10);
    bar.add_css_class("bar");
    let button = |label: &str, act: fn(&WebView)| {
        let b = gtk4::Button::with_label(label);
        let v = view.clone();
        b.connect_clicked(move |_| act(&v));
        bar.append(&b);
    };
    button("Back", |v| v.go_back());
    button("Forward", |v| v.go_forward());
    button("Reload", |v| v.reload());

    let address = gtk4::Entry::builder().hexpand(true).placeholder_text("Address or search").build();
    let v = view.clone();
    address.connect_activate(move |e| {
        let t = e.text().trim().to_string();
        let uri = if t.starts_with("https://") || t.starts_with("http://") {
            t
        } else if t.contains('.') && !t.contains(' ') {
            format!("https://{t}")
        } else {
            format!("https://duckduckgo.com/?q={}", glib::Uri::escape_string(&t, None, false))
        };
        v.load_uri(&uri);
        v.grab_focus();
    });
    let editing = Rc::new(Cell::new(false));
    let focus = gtk4::EventControllerFocus::new();
    let (on, off) = (editing.clone(), editing.clone());
    focus.connect_enter(move |_| on.set(true));
    focus.connect_leave(move |_| off.set(false));
    address.add_controller(focus);
    let e = address.clone();
    view.connect_uri_notify(move |v| {
        if !editing.get() {
            e.set_text(&v.uri().unwrap_or_default());
        }
    });
    bar.append(&address);

    let page = gtk4::Box::new(gtk4::Orientation::Vertical, 0);
    view.set_vexpand(true);
    page.append(&bar);
    page.append(view);
    let win = window(&page, "Browser");
    let w = win.clone();
    view.connect_close(move |_| w.close());
    (win, address)
}

fn window(child: &impl IsA<gtk4::Widget>, title: &str) -> gtk4::Window {
    gtk4::Window::builder().title(title).child(child).decorated(false).default_width(1280).default_height(800).build()
}
