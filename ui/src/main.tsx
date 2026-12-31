import { createRoot } from "react-dom/client";
import { App } from "./App";
import "./app.css";

// The image sizes the whole display. An ordinary browser has to be told; ?scale=2 tries another size.
if (import.meta.env.DEV) {
  const fit = () => {
    const { width, height } = window.screen;
    const dpr = window.devicePixelRatio;
    // As in nix/image/session.nix.
    const whole = Math.min(Math.max(width, height) / 2048, Math.min(width, height) / 1152) * dpr;
    const wanted = Math.min(4, Math.max(1, Math.floor(whole * 8) / 8));
    const scale = Number(new URLSearchParams(location.search).get("scale")) || Math.max(1, wanted / dpr);
    document.documentElement.style.setProperty("zoom", String(scale));
    document.documentElement.style.setProperty("--m-zoom", String(scale));
  };
  fit();
  window.addEventListener("resize", fit);
}

// Read now: each character is in a file of its own, and would be an empty box until that is read.
void document.fonts.load('800 20px "Shippori Mincho B1"', "保護解錠系統監視世代復旧無線通信電源");

createRoot(document.getElementById("root")!).render(<App />);
