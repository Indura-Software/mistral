import custom from "./custom";
import type { Status } from "./daemon";
import { EvaWaveform } from "./evangelion/waveform";
import { FINE, Scene, type Paint } from "./scene";
import type { Slots } from "./slots";
import { stretched, Swell } from "./swell";

const { Backdrop }: Slots = custom;

interface BackgroundProps {
  choice: Status["config"]["backdrop"];
  /** The theme's own picture, if it has one. */
  scene: (() => Paint) | undefined;
  mood: "idle" | "locked" | "busy" | "error";
  calm: boolean;
}

export function Background({ choice, scene, mood, calm }: BackgroundProps) {
  if (Backdrop) {
    return (
      <div className="m-back" aria-hidden="true">
        <Backdrop state={mood} calm={calm} />
      </div>
    );
  }
  if (choice === "none") return null;
  if (choice === "auto" && scene) return <Scene make={scene} calm={calm} />;
  return (
    <Swell calm={calm}>
      {choice !== "swell" && (
        // The two waves drift apart while something is locked and close up once it is open.
        <EvaWaveform
          phase={{ idle: 4, busy: 18, locked: 21, error: 46 }[mood]}
          axis={false}
          rails={false}
          grid={false}
          amplitude={0.3}
          cycles={2}
          bend={stretched}
          speed={0.5}
          density={FINE ? undefined : 1}
          paused={calm}
          colors={{ background: "transparent" }}
        />
      )}
    </Swell>
  );
}
