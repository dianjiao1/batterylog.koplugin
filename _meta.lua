local _ = require("gettext")
return {
    fullname = _("Battery log"),
    version = "0.1.0",
    description = _([[Records battery level together with screen light, Wi-Fi, Bluetooth, the screen in use and processes, and shows what drains the battery. No timers: it samples only while the device is already awake.]]),
}
