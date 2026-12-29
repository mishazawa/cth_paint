# CTH-480 protocol on macOS

Research for issue #4. The question: what the Wacom CTH-480 (Intuos Pen & Touch S, USB `056a:0302`, Linux name "Wacom Intuos PT S", Linux type `INTUOSHT`) sends, and how a macOS 15 app takes it over with no Wacom driver.

Every claim below is tagged with its source. Facts marked **Unconfirmed** could not be pinned to a primary source. The recorder (`tools/record.swift`) is the way to settle them on the real device.

## Sources

| Tag | Source | Version used |
|---|---|---|
| `wac.c` | Linux `drivers/hid/wacom_wac.c`, https://raw.githubusercontent.com/torvalds/linux/master/drivers/hid/wacom_wac.c | `master`, fetched 2026-12-29 |
| `sys.c` | Linux `drivers/hid/wacom_sys.c` (same path) | same |
| `wac.h` | Linux `drivers/hid/wacom_wac.h` (same path) | same |
| `usbhid` | Linux `drivers/hid/usbhid/hid-core.c` | same |
| `iw` | linuxwacom/input-wacom git history, https://github.com/linuxwacom/input-wacom | commit `08bb7df` "Add support for three new Intuos devices" (2013-12-05) |
| `libwacom` | `data/wacom-intuos-s-pt.tablet`, https://github.com/linuxwacom/libwacom | `06e34fb` |
| `desc-470` | HID descriptors and `lsusb` of the **CTH-470** (Bamboo Capture, `056a:00de`, Linux type `BAMBOO_PT`, the CTH-480's direct predecessor), https://github.com/linuxwacom/wacom-hid-descriptors, folder `Wacom Bamboo Capture/sysinfo.ZSsZRvwMAD` | HEAD as of 2026-12-29. The repo has **no CTH-480 dump**. |
| `IOHIDDevice.h` | Apple IOKitUser `hid.subproj/IOHIDDevice.h`, https://github.com/apple-oss-distributions/IOKitUser | `IOKitUser-100231.100.18.0.1` |
| `IOHIDLib.h/.c` | Apple IOKitUser `hidsystem.subproj/IOHIDLib.h`, `IOHIDLib.c` | same |
| `IOHIDFamily` | Apple IOHIDFamily: `IOHIDFamily/IOHIDDevice.cpp`, `IOHIDFamily/IOHIDLibUserClient.cpp`, `IOHIDLib/IOHIDDeviceClass.m`, https://github.com/apple-oss-distributions/IOHIDFamily | `IOHIDFamily-2238.100.59` |
| `apple-doc` | developer.apple.com documentation (JSON behind the pages): `IOHIDManagerOpen`, `IOHIDManagerRegisterDeviceRemovalCallback`, `com.apple.security.device.usb`, App Sandbox | fetched 2026-12-29 |

Line numbers refer to the versions above.

---

## 1. HID interfaces, report IDs, lengths, usage pages

### What Linux knows about 0x0302

- Features entry (`wac.c` 5070–5073, `wacom_features_0x302`): name "Wacom Intuos PT S", `x_max 15200`, `y_max 9500`, `pressure_max 1023`, `distance_max 31`, type `INTUOSHT`, resolution `WACOM_INTUOS_RES` both axes, `.touch_max = 16`, `.check_for_hid_type = true, .hid_type = HID_TYPE_USBNONE`.
- `wacom_probe` (`sys.c` 2950) returns `-ENODEV` when `check_for_hid_type && hid_type != hdev->type`. `usbhid` (hid-core.c 1416–1420) sets `HID_TYPE_USBMOUSE` when `bInterfaceProtocol == USB_INTERFACE_PROTOCOL_MOUSE` and `HID_TYPE_USBNONE` when `bInterfaceProtocol == 0`. So **Linux binds the wacom driver only to the CTH-480 interfaces whose `bInterfaceProtocol` is 0** (non-boot). The original 2013 patch says the same thing in another form: `USB_DEVICE_DETAILED(0x302, USB_CLASS_HID, 0, 0)` (`iw` 08bb7df). The check suggests the device also has a boot-protocol (mouse) interface that the driver skips on purpose. **Unconfirmed:** how many interfaces the CTH-480 has and which one is the boot mouse. No `lsusb -v` dump of `056a:0302` was found in a primary source.
- Linux tells pen and touch apart by the **largest input report** on the interface (`wacom_compute_pktlen`, `sys.c` 2284; used in `wacom_parse_and_register`, `sys.c` 2469). The length includes the report-ID byte:
  - `WACOM_PKGLEN_BBPEN 10` → pen interface (`wac.h` 23; dispatch in `wacom_bpt_irq`, `wac.c` 3463–3477, which also accepts `WACOM_PKGLEN_BBFUN 9`).
  - `WACOM_PKGLEN_BBTOUCH3 64` → touch interface. `wacom_setup_device_quirks` (`wac.c` 3846–3871) marks it `TOUCH | PAD`: **the express keys arrive on the touch interface**. Touch `x_max`/`y_max` are forced to **4096** because "Bamboo 3rd gen have no useful data about its touch interface in its HID descriptor".
- In `wacom_raw_event` (`sys.c` 170–189), `data[0]` is the report ID and `size` counts it. All offsets below follow that convention.

### Report IDs seen on this family

| ID | Where | Length (with ID) | Meaning | Source |
|---|---|---|---|---|
| 1 | pen interface | 4 on CTH-470 | Mouse-mode report: 5 buttons + relative X/Y as int8. Generic Desktop page, Mouse application collection. | `desc-470` |
| 2 | pen interface | 10 | Tablet-mode pen packet (`WACOM_REPORT_PENABLED 2`, `wac.h` 42) | `wac.c` 3390, `desc-470` |
| 2 | touch interface | 64 | Touch and express-key frame (checked as `data[0] != 0x02`, `wac.c` 3357) | `wac.c`, `desc-470` |
| 3 | touch interface | 64 on CTH-470 | Declared, constant; no Linux handler for INTUOSHT | `desc-470` |
| 192 (0xC0) | not certain; pen interface on CTH-470 | 10 on CTH-470 | Status: touch switch, wireless module, battery (`WACOM_REPORT_USB 192`, `wac.h` 63) | `wac.c` 3608–3637, 3733–3740 |
| 128 (0x80) | wireless receiver, interface 0 | 32 | Wireless link and battery (`WACOM_REPORT_WL`, `WACOM_PKGLEN_WIRELESS 32`) | `wac.c` 3569–3606 |

### Usage pages (from the CTH-470 descriptor; the CTH-480's own descriptor is **unconfirmed**)

- **Pen interface:** two top-level collections.
  - Generic Desktop (0x01) / Mouse (0x02), report 1.
  - Digitizer (0x0D) / Digitizer (0x01), report 2. Report 2's input payload is 9 bytes on vendor page 0xFF00 usage 0x01. The collection also holds the feature reports: 2, 3, 4, 5 (1 byte each), 16 (2), 17 (16), 19, 32, 33 (1), 20 and 48 (31), 49 (4), and input report 192 (9).
  - On macOS the primary usage is probably 0x01/0x02 (Mouse), because that collection comes first. **Unconfirmed.**
- **Touch interface:** Vendor page 0xFF00, usage 0x80, logical collection, input reports 2 and 3 of 63 bytes each, no feature reports.
- Do not match on usage page alone. Match on VID/PID, then tell the interfaces apart by `kIOHIDMaxInputReportSizeKey` (10 vs 64), as Linux does.

## 2. The mode switch

Code: `_wacom_query_tablet_data` (`sys.c` 690–729), `wacom_set_device_mode` (`sys.c` 589–628), `wacom_set_report` / `wacom_get_report` (`sys.c` 17–48).

- **Pen interface:** the `PEN` branch picks `mode_report = 2, mode_value = 2` when `type <= BAMBOO_PT`. `INTUOSHT` sits below `BAMBOO_PT` in the enum (`wac.h` 228–232), so the branch applies.
- **Touch interface: nothing is sent.** The `TOUCH` branch only sets a mode for `type > TABLETPC`, `WACOM_24HDT`, `WACOM_27QHDT` and `BAMBOO_PAD`. `INTUOSHT` is none of those, so `mode_report` stays at the `-1` set in `wacom_probe` (`sys.c` 2954), and `wacom_set_device_mode` returns at once (`sys.c` 598). The touch interface reports in Wacom format without any switch.
- **Exact bytes:** a buffer of `hid_report_len(report 2)` bytes. That is 2 bytes when feature report 2 has a 1-byte payload, as on CTH-470 (**unconfirmed for CTH-480**). The buffer is `[0x02, 0x02]`: byte 0 is the report ID, byte 1 is the mode value. It goes out as HID `SET_REPORT`, type Feature, report ID 2 (`hid_hw_raw_request(hdev, buf[0], …)`).
- **Readback:** right after, `GET_REPORT` Feature ID 2 with the same length. The loop repeats while `rep_data[1] != wacom_wac->mode_report`, at most `WAC_MSG_RETRIES = 5` more times (`sys.c` 10, 611–623), so up to 6 set+get rounds.
  - Note: the loop compares the readback with the **report ID**, not the mode value. For this device both are 2, so in practice it checks "byte 1 reads back as 2".
  - Each set and get is called with `retries = 1`, so a timeout or `EAGAIN` is not retried inside the call.
  - A failure is not fatal: "if query fails it is not a hard failure" (`sys.c` 2571, comment in `wacom_parse_and_register`).
- **Timing:** `wacom_query_tablet_data` runs the switch **1000 ms after probe** as delayed work (`sys.c` 1768–1771, `wacom_init_work` 1760). It runs again on every `resume` and `reset_resume` (`sys.c` 3029–3047, comment "switch to wacom mode first"). Linux therefore assumes the tablet loses the mode across suspend and reset.
- **Switching back:** Linux never sends a mouse-mode value. **Unconfirmed:** which value, if any, restores mouse mode. Replugging the tablet does.

## 3. Pen packet (tablet mode), `wacom_bpt_pen`, `wac.c` 3382–3461

10 bytes, `data[0] == 0x02`:

| Byte | Bits | Meaning | Valid when |
|---|---|---|---|
| 0 | | report ID 0x02 | always |
| 1 | 0x80 | **range**: tool within sensing range (also sets `stylus_in_proximity`) | always |
| 1 | 0x40 | **prox**: x/y and tool type valid | always |
| 1 | 0x20 | **rdy**: pressure and buttons valid | always |
| 1 | 0x08 | eraser end (`BTN_TOOL_RUBBER`, id `ERASER_DEVICE_ID 0x0A`); otherwise pen (`STYLUS_DEVICE_ID 0x02`) | prox |
| 1 | 0x04 | side button 2 (`BTN_STYLUS2`) | rdy |
| 1 | 0x02 | side button 1 (`BTN_STYLUS`) | rdy |
| 1 | 0x01 | tip touching (`BTN_TOUCH`) | rdy |
| 2–3 | LE16 | x, 0…15200 | prox |
| 4–5 | LE16 | y, 0…9500 | prox |
| 6–7 | LE16 | pressure, 0…1023 | rdy |
| 8 | u8 | raw distance. Linux reports `distance = 31 − data[8]` when `data[8] <= 31`, else 0. The raw value grows past 31 once the tip touches. | range |
| 9 | | unused by Linux | |

- Linux keeps the last x/y while prox is off but range is on, and on leaving range (`range == 0`) it sends the tool-out event.
- Ranges come from `wacom_features_0x302` and `wacom_setup_pen_input_capabilities` (`wac.c` 3980–4008, `INTUOSHT` case 4125–4140: `ABS_DISTANCE 0…distance_max`, tools pen and rubber, two stylus buttons).
- **Resolution:** `WACOM_INTUOS_RES 100` (`wac.c` 16), in units per mm (the HID-unit convention Linux uses). 15200 × 9500 is therefore **152 × 95 mm**, which agrees with libwacom's "Pen active area: 6.0 x 3.7in".
- **Unconfirmed:** which physical side button is bit 0x02 and which is 0x04. The recorder's "lower then upper button" step will show it.

## 4. Touch packet, `wacom_bpt3_touch`, `wacom_bpt3_touch_msg`, `wacom_bpt3_button_msg`, `wac.c` 3277–3380

**Frame** (64 bytes, `data[0] == 0x02`):
- `data[1] & 0x07` is the number of messages in this frame. That allows up to 7, though the comment says "up to 7 fixed sized 8-byte messages starting at data[2]".
- Message *i* starts at `2 + 8*i`, and its first byte is the message ID:
  - **2…17**: finger contact (16 fingers, `touch_max = 16`). Linux maps the ID to an MT slot by key, `input_mt_get_slot_by_key(input, data[0])`.
  - **128**: express-key message.
  - Any other ID is ignored.
- With up to 16 fingers, one frame cannot hold all contacts, so contacts are spread over several frames. Linux updates only the slots it receives (`input_mt_sync_frame`).

**Finger message** (8 bytes, `m` = message start):

| Byte | Meaning |
|---|---|
| m+0 | contact ID 2…17 |
| m+1 | 0x80 = touching. When the bit is clear, the contact is lifted. |
| m+2, m+3, m+4 | `x = (m[2] << 4) | (m[4] >> 4)`, `y = (m[3] << 4) | (m[4] & 0x0F)`: 12-bit, range 0…4096 (`x_max = y_max = 4096`, `wac.c` 3866–3867) |
| m+5 | width, reported by Linux as `m[5] * 100` (the `INTUOSPS…INTUOSHT2` branch, `wac.c` 3306–3308, which includes INTUOSHT) |
| m+6 | height, reported as `m[6] * 100` |
| m+7 | not used |

- **Touch coordinate scale:** both axes span 0…4096 over the same active area. Linux takes the touch physical size from the pen defaults (`wacom_set_default_phy`, `sys.c` 2242: 152 × 95 mm), so touch resolution is about 27 units/mm in x and about 43 units/mm in y. The axes are **not isotropic**, so scale them separately. This is derived from the code, not stated there.
- **Touch versus pen:** with the `touch_arbitration` module parameter on (the default, `wac.c` 29), Linux drops touch while the pen is in range (`report_touch_events`, `wac.c` 901), and delays pen events while a finger is down (`delay_pen_events`, `wac.c` 906). cth_paint should probably do the same.
- **Touch switch** (hardware slider, top-right edge per libwacom): reported in status report 0xC0, `data[8] & 0x40`, and over wireless in report 0x80, `data[5] & 0x40`. Linux reports it as `SW_MUTE_DEVICE`, where set means touch off (`wacom_status_irq` `wac.c` 3617–3621, `wacom_report_touch_mute` 559).

**Express-key message** (ID 128), `wacom_bpt3_button_msg`, INTUOSHT branch `wac.c` 3340–3342, plus 3347–3348:

| `m[1]` bit | Linux key | libwacom label |
|---|---|---|
| 0x01 | `BTN_RIGHT` | A |
| 0x02 | `BTN_LEFT` (INTUOSHT; older Bamboos have this swapped with 0x08) | B |
| 0x04 | `BTN_FORWARD` | C |
| 0x08 | `BTN_BACK` | D |

- The libwacom file maps "A=RIGHT, B=LEFT, C=FORWARD, D=BACKWARD" and draws A and B as the left pair, C and D as the right pair, all on the top edge (`[Buttons] Top=A;B;C;D`). **Unconfirmed:** the exact physical order inside each pair. The recorder's express-key step will settle it.

## 5. Wireless kit ACK-40401

- **The receiver is a separate USB device.** Linux has `wacom_features_0x84 = { "Wacom Wireless Receiver", .type = WIRELESS, .touch_max = 16 }` (`wac.c` 5020) and `USB_DEVICE_WACOM(0x84)` (`wac.c` 5262).
  - Interface 0 is the monitor (`WACOM_DEVICETYPE_WL_MONITOR`, `sys.c` 744–755). Interfaces 1 and 2 are stylus and touch (`wacom_wireless_work`, `sys.c` 2606–2690; needs `bNumInterfaces >= 3`).
  - When a tablet connects, the receiver reports the tablet's PID. Linux then looks up that PID (0x302) and re-probes interfaces 1 and 2 with the **tablet's** feature entry, so the same `INTUOSHT` parsers (`wacom_bpt_irq`) run on them.
  - So under wireless the app sees `056a:0084`, not `056a:0302`, and should match both PIDs.
- **Monitor report:** ID 128, 32 bytes (`wacom_wireless_irq`, `wac.c` 3569–3606):
  - `data[1] & 0x01`: tablet connected.
  - `data[5] & 0x3F`: battery 0…31 (Linux scales it ×100/31 to a percentage).
  - `data[5] & 0x80`: charging.
  - `data[5] & 0x40`: touch switch (INTUOSHT with touch).
  - `data[6..7]`: **big-endian** PID of the connected tablet. 0 or "not connected" means disconnected.
- **No mode switch over wireless.** `wacom_parse_and_register(…, wireless = true)` skips `wacom_query_tablet_data` (`sys.c` 2570–2573). **Unconfirmed:** whether the receiver already delivers tablet-mode packets, and whether its packet lengths match the wired 10 and 64 bytes.
- **Over USB with the module fitted:** status report 0xC0 carries `data[9] & 0x02` "wireless module is attached", `data[8] & 0x3F` battery and `data[8] & 0x80` charging (`wacom_status_irq`, `wac.c` 3623–3635). Linux creates a battery device only while the module is attached. The input-wacom commits 1b4eaa5 and 40824d3 say these status packets "are also sent by … last-generation Bamboo tablets when using a wired connection".
- **Compatibility of ACK-40401 with the CTH-480: Unconfirmed from a primary source.** Wacom's support page could not be reached from this session. Indirect evidence:
  - The patch that added 0x302 also "updates the driver to process wireless devices that do not support touch interface" (`iw` 08bb7df).
  - `wacom_wireless_irq` special-cases `INTUOSHT`.
  - Retail listings name Bamboo and Intuos5 models; none seen named the CTH-480 explicitly.

## 6. macOS side

**Matching.** `IOHIDManagerSetDeviceMatching` or `…Multiple` with `kIOHIDVendorIDKey 0x056A` and `kIOHIDProductIDKey` 0x0302 (and 0x0084 for wireless). Each matching interface appears as its own `IOHIDDevice`. Register `IOHIDManagerRegisterDeviceMatchingCallback` and `IOHIDManagerRegisterDeviceRemovalCallback`; the removal callback fires "in most cases … when a device is unplugged" (`apple-doc`). Tell the interfaces apart by `kIOHIDMaxInputReportSizeKey` (see §1).

**Input Monitoring (TCC).**
- `IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)` asks for `kTCCServiceListenEvent`, which is Input Monitoring in System Settings (`IOHIDLib.c` 152–175). It blocks until the user answers. `IOHIDCheckAccess` checks without prompting (`IOHIDLib.h` 180–213, macOS 10.15+). If you never call it, the request "will be made on the process's behalf in IOHIDManagerOpen/IOHIDDeviceOpen calls".
- TCC is only enforced on devices that carry `kIOHIDRequiresTCCAuthorizationKey`. The kernel sets it when the device conforms to **Generic Desktop Keyboard, Generic Desktop Mouse, or Digitizer TouchPad** (`IOHIDFamily/IOHIDDevice.cpp` 526–530). Without the grant, open fails with `kIOReturnNotPermitted` ("TCC deny IOHIDDeviceOpen", `IOHIDDeviceClass.m` 510–534).
- The CTH-480 pen interface very likely has a Mouse collection (it does on the CTH-470), so **the app needs Input Monitoring**. The vendor-page touch interface may not need it (**unconfirmed**).
- The grant is per app: Terminal for the recorder, cth_paint itself for the app.

**Seize (`kIOHIDOptionsTypeSeizeDevice`).**
- Exclusive open via `IOHIDManagerOpen` or `IOHIDDeviceOpen` (`IOHIDDevice.h` 86–102, `apple-doc`).
- Only **keyboards** (primary usage GD Keyboard or Keypad) need an admin or privileged client to seize. For other devices the only check is `clientHasPrivilege(kIOClientPrivilegeLocalUser)` (`IOHIDLibUserClient.cpp` 709–714). A normal user app can therefore seize the tablet interfaces; no entitlement is needed.
- On seize the kernel sends `kIOMessageServiceIsRequestingClose` to the other clients, and the pointing driver gets `kIOHIDSystemDeviceSeizeRequestMessage` (`IOHIDDevice.cpp` 1228–1238). Other user clients then get `kIOReturnExclusiveAccess`, and "reports will be dropped until the seizing client closes" (`IOHIDDeviceClass.m` 588–595).
- Recommendation: seizing is **optional**. Use it if mouse-mode reports or touch would otherwise drive the system cursor while cth_paint owns the tablet. It is released automatically when the app closes the device or exits.
- **Unconfirmed:** whether macOS ignores the vendor-page report 2 in tablet mode (i.e. whether the cursor stops following the pen without seizing). The recorder's step 2 shows this: if the cursor stops moving after the switch, macOS ignores it.

**Feature reports (`IOHIDDeviceSetReport`).**
- Apple's header says: "reportID — ID of the report being sent. If the device supports multiple reports, this should **also be set in the first byte of the report**" (`IOHIDDevice.h` 642–660).
- So the call is `IOHIDDeviceSetReport(dev, kIOHIDReportTypeFeature, 2, [0x02, 0x02], 2)`. The library passes `reportID` and the buffer through unchanged (`IOHIDDeviceClass.m` 1364–1450).
- The device must already be open: otherwise you get `kIOReturnNotOpen`. Opening through `IOHIDManagerOpen` covers it.
- `IOHIDDeviceGetReport(dev, kIOHIDReportTypeFeature, 2, buf, &len)` reads it back. **Unconfirmed:** whether macOS puts the report ID in `buf[0]`; Linux expects `[0x02, 0x02]`. Check byte 1, or log the whole buffer.

**Input reports.** `IOHIDManagerRegisterInputReportCallback` or `IOHIDDeviceRegisterInputReportCallback` hand over the raw report buffer, sized at most to the device's max input report, with its report ID (`IOHIDDeviceClass.m` 1190–1245). **Unconfirmed:** whether byte 0 of that buffer is the report ID, as on Linux. It is expected for numbered reports, and the recorder's `in` lines will show it.

**Unplug.** The removal callback fires and the `IOHIDDeviceRef` becomes invalid. On replug a new device matches, still in mouse mode, so send the switch again from the matching callback, not once at launch.

**Sleep and wake.** **Unconfirmed on macOS.** Linux re-sends the mode on `resume` and `reset_resume` (`sys.c` 3029–3047), so expect the tablet to come back in mouse mode. Two safe ways to handle it:
1. Re-send the switch on system wake (e.g. `NSWorkspace.didWakeNotification`) and on every matching callback.
2. Treat a report-ID-1 (mouse-mode) packet on the pen interface as "mode lost, switch again".

**App Sandbox.**
- The documented hardware entitlement is `com.apple.security.device.usb`: "A Boolean value indicating whether your app may interact with USB devices … through USB device access APIs" (`apple-doc`).
- Apple's App Sandbox entitlement list has **no `com.apple.security.device.hid`**; the `.../com.apple.security.device.hid` doc page returns 404.
- **Unconfirmed in Apple docs:** whether `device.usb` is what lets a sandboxed app open IOHID devices. That it does is widely reported but not documented.
- A non-sandboxed app (fine for this personal tool) needs no entitlement. Under Hardened Runtime no HID-specific exception exists either. Input Monitoring is required either way.

## 7. Pressure in mouse mode

**No.** In mouse mode the pen interface sends report 1: 5 button bits and relative X/Y as signed 8-bit values (`desc-470`). It has no pressure, absolute position, eraser or distance field.
- Linux's own comment: tablets "power-up in a mode which sends mouse-like reports … To get absolute position, pressure data, etc. … it is necessary to switch the tablet … into one which sends the full range of tablet data" (`sys.c` 682–688).
- `wacom_bpt_irq` has no handler for report 1.
- The CTH-480's report 1 layout itself is **unconfirmed** (descriptor taken from CTH-470), but the conclusion does not depend on it.

---

## Corrections to tools/record.swift

`tools/record.swift` was not changed. Items, most important first:

1. **The mode switch goes to every interface; Linux sends it only to the pen interface.** `devs.forEach(setTabletMode)` also hits the touch interface, and the boot-mouse interface if there is one. Linux never sends a mode report to the INTUOSHT touch interface (§2), and on the CTH-470 that interface declares no feature reports at all. It will most likely just fail, and the `mode` line will record the error. Still, send it only to the interface whose `kIOHIDMaxInputReportSizeKey` is 10 (or that declares feature report 2), so the recording matches what the app will do.
2. **Fallback length.** It tries `len = 2` first, which is correct (`[0x02, 0x02]`, report ID in byte 0, as Apple's header requires). If that fails it retries with `kIOHIDMaxFeatureReportSizeKey` bytes (32 on the CTH-470). That sends a report longer than report 2 is declared, which Linux never does. Prefer the length of report 2 itself (from its elements, or just 2) and retry the same length a few times, as Linux does (up to 6 rounds).
3. **Readback is not checked.** Linux repeats set+get until readback byte 1 equals 2 (§2). The recorder logs one get and stops, even if byte 1 is not 2. For a recorder that is acceptable, since the data is in the log. The app should loop.
4. **Timing.** Linux waits 1 s after the device appears before switching. The recorder switches only after the user finishes step 1, which is later, so there is no problem. The app should not switch inside the first moments after matching without retrying.
5. **Header comment example.** The example `dev` line says `page=0x000d usage=0x0002`. On the CTH-470 the pen interface's digitizer collection is usage 0x0D/0x01, and its first collection is GD Mouse (0x01/0x02), which is probably what macOS reports as primary. This is cosmetic.
6. **No removal or wake handling.** If the tablet is replugged or the Mac sleeps mid-recording, the mode is lost and later steps record mouse-mode packets. Either note this in the instructions or re-switch on matching.

Items checked and found fine: opening without seize (the step-1 mouse-mode capture needs the system to see the pen too); `IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)` before `IOHIDManagerOpen`; matching by vendor only, which also catches the 0x0084 receiver; recording raw input reports with timestamps.

## What the recorder should settle (open items)

- Number of USB interfaces on the CTH-480, their usage pages, and the full report descriptors (`desc` lines).
- Whether feature report 2 is 2 bytes, and what `GetReport` returns (`mode` lines).
- Whether input report buffers start with the report-ID byte (`in` lines: pen packets should start `02`, mouse packets `01`).
- Whether the system cursor stops following the pen after the switch.
- Which side button is 0x02 and which is 0x04, and the physical order of the express keys.
- Whether status report 0xC0 appears, and on which interface.
- Wireless: the receiver's PID, interfaces and packet lengths, and whether a switch is needed (only if the kit is used).
