#ifndef DROID_H
#define DROID_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct DroidPanel DroidPanel;

typedef enum {
    DroidReadError = -1, DroidReadIdle, DroidReadUpdated, DroidReadClosed
} DroidRead;

typedef enum {
    DroidUp, DroidDown, DroidRight, DroidLeft, DroidHome, DroidEnd,
    DroidPageUp, DroidPageDown, DroidInsert, DroidDelete, DroidBackspace,
    DroidEnter, DroidTab, DroidEscape,
    DroidF1, DroidF2, DroidF3, DroidF4, DroidF5, DroidF6, DroidF7, DroidF8, DroidF9, DroidF10, DroidF11, DroidF12,
    DroidKeypad0, DroidKeypad1, DroidKeypad2, DroidKeypad3, DroidKeypad4, DroidKeypad5,
    DroidKeypad6, DroidKeypad7, DroidKeypad8, DroidKeypad9, DroidKeypadDecimal, DroidKeypadDivide,
    DroidKeypadMultiply, DroidKeypadSubtract, DroidKeypadAdd, DroidKeypadEnter, DroidKeypadEqual
} DroidKey;

enum {
    DroidShift = 1, DroidAlt = 2, DroidControl = 4,
    DroidBold = 1, DroidFaint = 2, DroidItalic = 4, DroidUnderline = 8,
    DroidInverse = 16, DroidStrikethrough = 32
};

typedef struct {
    size_t rows, cols, cursor_row, cursor_col, history_rows;
    uint64_t history_added;
    bool cursor_visible, alternate;
} DroidScreen;

typedef struct {
    const uint32_t *combining;
    size_t combining_count;
    uint32_t scalar;
    uint32_t foreground, background;
    uint8_t width, flags;
} DroidCell;

/* Call each panel on a single serial queue. Cell pointers expire on mutation. */
DroidPanel *droid_open(uint16_t rows, uint16_t cols, const char *directory);
void droid_close(DroidPanel *panel);
int droid_fd(const DroidPanel *panel);
bool droid_resize(DroidPanel *panel, uint16_t rows, uint16_t cols);
DroidRead droid_read(DroidPanel *panel);
bool droid_write(DroidPanel *panel);
bool droid_has_input(const DroidPanel *panel);
bool droid_text(DroidPanel *panel, const uint8_t *text, size_t length, bool paste);
bool droid_key(DroidPanel *panel, DroidKey key, uint8_t modifiers);
bool droid_control(DroidPanel *panel, uint8_t ascii, bool alt);
DroidScreen droid_screen(const DroidPanel *panel);
/* Zero means the row ends with a hard line break. */
size_t droid_wrap(const DroidPanel *panel, size_t scroll, size_t row);
DroidCell droid_cell(const DroidPanel *panel, size_t scroll, size_t row, size_t col);

#endif
