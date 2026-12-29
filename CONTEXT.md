# cth_paint

A raster paint program for macOS with a built-in driver for one tablet, the Wacom CTH-480: the app reads the tablet itself instead of relying on a system driver.

## Tablet

**Tablet**:
The Wacom CTH-480 (Intuos Pen & Touch S, USB 056a:0302), the only device the built-in driver supports.
_Avoid_: device, digitizer, Wacom (alone)

**Pen**:
The tablet's stylus; it has a tip, an eraser end and two side buttons.
_Avoid_: stylus, brush (a brush is a painting tool, not hardware)

**Eraser end**:
The back end of the pen; the tablet reports it as a separate tool.
_Avoid_: rubber

**Express keys**:
The four buttons on the tablet's body.
_Avoid_: pad buttons, tablet buttons

**Mouse mode**:
The tablet's state at power-up, in which it behaves as a plain mouse and sends no pressure.
_Avoid_: default mode

**Tablet mode**:
The state the app switches the tablet into, in which it sends full pen packets (position, pressure, buttons, eraser end) that only cth_paint understands.
_Avoid_: native mode, raw mode

**Packet**:
One raw report the tablet sends over HID.
_Avoid_: report (outside HID code), event

**Sample recording**:
A file of packets recorded from the real tablet, with step markers, used as a test fixture.
_Avoid_: dump, log, capture
