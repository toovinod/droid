import { expect, test } from "bun:test";
import { Parser } from "../src/terminal/parser";
import { Screen } from "../src/terminal/screen";

const encoder = new TextEncoder();

test("preserves split UTF-8 and ANSI sequences across reads", () => {
  const screen = new Screen(10, 2);
  const parser = new Parser(screen);

  parser.feed(encoder.encode("\x1b[3"));
  parser.feed(Uint8Array.of(0x31, 0x6d, 0xc3));
  expect(screen.col).toBe(0);
  parser.feed(Uint8Array.of(0xa9));
  parser.feed(encoder.encode("\x1b[0m!"));

  expect(screen.cells[0]![0]).toMatchObject({ character: "é", style: { foreground: 1 } });
  expect(screen.cells[0]![1]).toMatchObject({ character: "!", style: { foreground: null } });
});

test("redraws an edited command line and ignores a split title sequence", () => {
  const screen = new Screen(10, 2);
  const parser = new Parser(screen);

  parser.feed(encoder.encode("pwdx\b\x1b[K\x1b]0;Ignored"));
  parser.feed(encoder.encode(" title\x1b"));
  parser.feed(encoder.encode("\\\r\n/work"));

  expect(screen.cells.map((row) => row.map((cell) => cell.character).join("").trimEnd()))
    .toEqual(["pwd", "/work"]);
});

test("wraps at the right edge and scrolls at the bottom", () => {
  const screen = new Screen(4, 2);
  const parser = new Parser(screen);
  parser.feed(encoder.encode("first\r\nlast"));

  expect(screen.cells.map((row) => row.map((cell) => cell.character).join("")))
    .toEqual(["t   ", "last"]);
  expect([screen.row, screen.col]).toEqual([1, 3]);
});
