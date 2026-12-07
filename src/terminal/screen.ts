export type CellStyle = Readonly<{
  foreground: number | null;
  background: number | null;
  bold: boolean;
  inverse: boolean;
}>;

export type Cell = Readonly<{ character: string; style: CellStyle }>;

const defaultStyle: CellStyle = {
  foreground: null,
  background: null,
  bold: false,
  inverse: false,
};

export class Screen {
  readonly cells: Cell[][];
  row = 0;
  col = 0;
  cursorVisible = true;
  bracketedPaste = false;
  applicationCursor = false;
  private style = defaultStyle;
  private wrapPending = false;

  constructor(readonly cols: number, readonly rows: number) {
    this.cells = Array.from({ length: rows }, () => this.emptyRow());
  }

  putCharacter(character: string) {
    if (this.wrapPending) {
      this.carriageReturn();
      this.lineFeed();
    }

    this.cells[this.row]![this.col] = { character, style: this.style };
    if (this.col === this.cols - 1) this.wrapPending = true;
    else this.col++;
  }

  moveTo(row: number, col: number) {
    this.row = Math.max(0, Math.min(row, this.rows - 1));
    this.col = Math.max(0, Math.min(col, this.cols - 1));
    this.wrapPending = false;
  }

  carriageReturn() {
    this.moveTo(this.row, 0);
  }

  lineFeed() {
    this.wrapPending = false;
    if (this.row < this.rows - 1) {
      this.row++;
      return;
    }
    this.cells.shift();
    this.cells.push(this.emptyRow());
  }

  eraseLine(mode: number) {
    const row = this.cells[this.row]!;
    if (mode === 0) row.fill(this.blankCell(), this.col);
    if (mode === 1) row.fill(this.blankCell(), 0, this.col + 1);
    if (mode === 2) row.fill(this.blankCell());
    this.wrapPending = false;
  }

  eraseDisplay(mode: number) {
    if (mode === 2) {
      for (const row of this.cells) row.fill(this.blankCell());
      this.wrapPending = false;
      return;
    }
    if (mode !== 0 && mode !== 1) return;

    this.eraseLine(mode);
    const rows = mode === 0 ? this.cells.slice(this.row + 1) : this.cells.slice(0, this.row);
    for (const row of rows) row.fill(this.blankCell());
  }

  setStyle(changes: Partial<CellStyle>) {
    this.style = { ...this.style, ...changes };
  }

  resetStyle() {
    this.style = defaultStyle;
  }

  private blankCell(): Cell {
    return { character: " ", style: this.style };
  }

  private emptyRow() {
    return Array<Cell>(this.cols).fill(this.blankCell());
  }
}
