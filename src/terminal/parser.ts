import { Screen } from "./screen";

const escape = "\x1b";
type State = "text" | "escape" | "escape-intermediate" | "csi" | "string" | "string-escape";

export class Parser {
  private readonly decoder = new TextDecoder();
  private state: State = "text";
  private parameters = "";
  private allowBellTerminator = false;

  constructor(private readonly screen: Screen) {}

  feed(bytes: Uint8Array) {
    for (const character of this.decoder.decode(bytes, { stream: true })) {
      this.consume(character);
    }
  }

  private consume(character: string) {
    const code = character.charCodeAt(0);

    if (this.state === "string" || this.state === "string-escape") {
      if ((this.state === "string-escape" && character === "\\") ||
          (character === "\x07" && this.allowBellTerminator)) {
        this.state = "text";
      } else {
        this.state = character === escape ? "string-escape" : "string";
      }
      return;
    }

    if (character === escape) {
      this.state = "escape";
      return;
    }
    if (code < 0x20) {
      if (code === 0x18 || code === 0x1a) this.state = "text";
      this.control(character);
      return;
    }
    if (code === 0x7f) return;

    switch (this.state) {
      case "text":
        this.screen.putCharacter(character);
        break;
      case "escape":
        this.state = "text";
        if (character === "[") {
          this.parameters = "";
          this.state = "csi";
        } else if ("]PX^_".includes(character)) {
          this.allowBellTerminator = character === "]";
          this.state = "string";
        } else if (code >= 0x20 && code <= 0x2f) {
          this.state = "escape-intermediate";
        } else if (character === "D" || character === "E") {
          if (character === "E") this.screen.carriageReturn();
          this.screen.lineFeed();
        }
        break;
      case "escape-intermediate":
        if (code >= 0x30) this.state = "text";
        break;
      case "csi":
        if (code >= 0x40 && code <= 0x7e) {
          if (this.parameters.length < 64) this.csi(character);
          this.state = "text";
        } else if (this.parameters.length < 64) {
          this.parameters += character;
        }
        break;
    }
  }

  private control(character: string) {
    const screen = this.screen;
    switch (character) {
      case "\r": screen.carriageReturn(); break;
      case "\n": case "\v": case "\f": screen.lineFeed(); break;
      case "\b": screen.moveTo(screen.row, screen.col - 1); break;
      case "\t": screen.moveTo(screen.row, screen.col + (8 - screen.col % 8)); break;
    }
  }

  private csi(final: string) {
    if (!/^\??[0-9;]*$/.test(this.parameters)) return;

    const privateMode = this.parameters.startsWith("?");
    const params = this.parameters.slice(privateMode ? 1 : 0).split(";").map(Number);
    const first = params[0] ?? 0;
    const screen = this.screen;

    if (privateMode) {
      if (final !== "h" && final !== "l") return;
      const enabled = final === "h";
      for (const mode of params) {
        if (mode === 1) screen.applicationCursor = enabled;
        if (mode === 25) screen.cursorVisible = enabled;
        if (mode === 2004) screen.bracketedPaste = enabled;
      }
      return;
    }

    const count = first || 1;
    switch (final) {
      case "A": screen.moveTo(screen.row - count, screen.col); break;
      case "B": screen.moveTo(screen.row + count, screen.col); break;
      case "C": screen.moveTo(screen.row, screen.col + count); break;
      case "D": screen.moveTo(screen.row, screen.col - count); break;
      case "G": screen.moveTo(screen.row, count - 1); break;
      case "H": case "f": screen.moveTo(count - 1, (params[1] || 1) - 1); break;
      case "J": screen.eraseDisplay(first); break;
      case "K": screen.eraseLine(first); break;
      case "m": this.setGraphics(params); break;
    }
  }

  private setGraphics(params: number[]) {
    const screen = this.screen;
    for (let index = 0; index < params.length; index++) {
      const value = params[index]!;
      if (value === 38 || value === 48) {
        // Consume extended colors as one operation. Version 1 draws 16 ANSI colors.
        const format = params[index + 1];
        if (format !== 2 && format !== 5) break;
        index += format === 2 ? 4 : 2;
      } else if (value === 0) screen.resetStyle();
      else if (value === 1 || value === 22) screen.setStyle({ bold: value === 1 });
      else if (value === 7 || value === 27) screen.setStyle({ inverse: value === 7 });
      else if (value === 39) screen.setStyle({ foreground: null });
      else if (value === 49) screen.setStyle({ background: null });
      else if (value >= 30 && value <= 37) screen.setStyle({ foreground: value - 30 });
      else if (value >= 40 && value <= 47) screen.setStyle({ background: value - 40 });
      else if (value >= 90 && value <= 97) screen.setStyle({ foreground: value - 82 });
      else if (value >= 100 && value <= 107) screen.setStyle({ background: value - 92 });
    }
  }
}
