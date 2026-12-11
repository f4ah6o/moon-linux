// The demo appends output to a text log, not a VT screen. Ignore terminal
// controls without swallowing visible text when an escape spans guest chunks.
export function createTerminalLogFilter() {
  let state = "text";
  return (chunk) => {
    let text = "";
    for (const ch of chunk) {
      const code = ch.charCodeAt(0);
      if (ch === "\x1b") {
        state = state === "controlString" ? "stringEscape" : "escape";
        continue;
      }
      switch (state) {
        case "escape":
          if (ch === "[") { state = "csi"; continue; }
          if ("]PX^_".includes(ch)) { state = "controlString"; continue; }
          if (code >= 0x20 && code <= 0x2f) continue;
          state = "text";
          if (code >= 0x30 && code <= 0x7e) continue;
          break;
        case "csi":
          if (code >= 0x20 && code <= 0x3f) continue;
          state = "text";
          if (code >= 0x40 && code <= 0x7e) continue;
          break;
        case "controlString":
          if (ch === "\x07" || ch === "\x9c") state = "text";
          continue;
        case "stringEscape":
          state = ch === "\\" ? "text" : "controlString";
          continue;
      }
      if (ch === "\x9b") { state = "csi"; continue; }
      if (ch === "\x9d") { state = "controlString"; continue; }
      if (ch === "\n" || ch === "\t" || (code >= 0x20 && (code < 0x7f || code > 0x9f))) {
        text += ch;
      }
    }
    return text;
  };
}
