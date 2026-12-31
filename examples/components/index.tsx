// Set `boot.loader.mistral.interface.components = ./this-folder;` and rebuild.
// This is built into the signed EFI file. It runs in the page that takes your
// disk passphrase, so treat other people's components like any other code you
// would run as root.
import type { Slots } from "../slots";
import "./style.css";

export default {
  Header: ({ name }) => <h1 className="my-name">{name.toLowerCase()}_</h1>,
  Backdrop: ({ state }) => (
    <div className="my-panel" data-state={state}>
      {{ idle: "ready", locked: "locked", busy: "working", error: "stopped" }[state]}
    </div>
  ),
} satisfies Slots;
