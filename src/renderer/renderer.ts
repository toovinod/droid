import type { Screen } from "../terminal/screen";

const cellWidth = 9;
const cellHeight = 19;
const foreground = "#e5e0d2";
const background = "#1d1e1b";
const cursor = "#bed18a";
const palette = [
  "#30312c", "#dc796d", "#9cbc75", "#d8af66", "#829fcb", "#b397c6", "#7db7b2", "#d5d2c8",
  "#717168", "#f2968a", "#b9d58c", "#eac784", "#a3bcea", "#d0afe2", "#9bd4cd", "#f4f0e6",
];
const normalFont = '14px Menlo, monospace';
const boldFont = 'bold 14px Menlo, monospace';

export function draw(canvas: HTMLCanvasElement, screen: Screen, focused: boolean) {
  const width = screen.cols * cellWidth;
  const height = screen.rows * cellHeight;
  const scale = window.devicePixelRatio;
  const pixelWidth = Math.round(width * scale);
  const pixelHeight = Math.round(height * scale);

  if (canvas.width !== pixelWidth || canvas.height !== pixelHeight) {
    canvas.width = pixelWidth;
    canvas.height = pixelHeight;
    canvas.style.width = `${width}px`;
    canvas.style.height = `${height}px`;
  }

  const context = canvas.getContext("2d")!;
  context.setTransform(scale, 0, 0, scale, 0, 0);
  context.textBaseline = "alphabetic";
  context.fillStyle = background;
  context.fillRect(0, 0, width, height);

  for (const [rowIndex, row] of screen.cells.entries()) {
    for (const [colIndex, cell] of row.entries()) {
      const x = colIndex * cellWidth;
      const y = rowIndex * cellHeight;
      const { style, character } = cell;
      const fg = style.foreground === null ? foreground : palette[style.foreground]!;
      const bg = style.background === null ? background : palette[style.background]!;

      if (style.background !== null || style.inverse) {
        context.fillStyle = style.inverse ? fg : bg;
        context.fillRect(x, y, cellWidth, cellHeight);
      }
      if (character !== " ") {
        context.fillStyle = style.inverse ? bg : fg;
        context.font = style.bold ? boldFont : normalFont;
        context.fillText(character, x, y + 14, cellWidth);
      }
    }
  }

  if (screen.cursorVisible && focused) {
    context.fillStyle = cursor;
    context.fillRect(screen.col * cellWidth, screen.row * cellHeight + cellHeight - 2, cellWidth, 2);
  }
}
