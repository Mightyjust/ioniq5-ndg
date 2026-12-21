// Android Auto page card (slot "aa"): the EV range + charging model for Google Maps. Loaded by NdgSlot with pg + hub.
import QtQuick 2.3

Item {
    id: cc
    property var pg: null
    property var hub: null
    width: pg ? pg.cw : 400
    height: (pg ? pg.ch : 280) + sizeH + thermalH      // = the card's own height (was pg.ch: the slot placed the next card over its bottom)
    property string evStatus: ""
    property int evSent: 0
    property string capSrc: ""              // the shim's own log: "capacity N Wh (source)", "charging curve SENT / NOT sent"
    property int curveSent: -1
    property int capWh: 0                   // the shim's "capacity N Wh" (BMS, cars.json entry or fallback)
    property string curveName: ""           // "charging curve SENT: <car name> (...)"
    property string carName: ""             // "car data: <car name> (why matched)"
    property string varName: ""             // "variant: <variant name> [status, verified] (why)" or "variant: none (why); ..."
    property string varWhy: ""
    property string varTag: ""              // "tested, verified" / "estimate, unverified"
    property bool inster: !(cc.hub && cc.hub.sup && cc.hub.sup.class && cc.hub.sup.class !== "inster")
    // ---- battery size (stick setting AA_EV_CAP_WH: 0 = Auto, else Wh) ----
    property int capSet: (cc.pg && cc.pg.set && cc.pg.set.AA_EV_CAP_WH !== undefined) ? cc.pg.set.AA_EV_CAP_WH : 0
    property real bmsWh: cc.hub ? cc.hub.num("CAPWH") : NaN
    property bool fromCar: cc.capSet === 0 && !isNaN(cc.bmsWh)              // Auto, and the car told us: nothing to decide
    property int sizeUser: -1                                               // -1 = not toggled: open only when it needs a look
    property bool sizeOpen: cc.sizeUser >= 0 ? cc.sizeUser === 1 : (!cc.fromCar && cc.capSet === 0)
    property int useWh: cc.capSet > 0 ? cc.capSet : (!isNaN(cc.bmsWh) ? Math.round(cc.bmsWh) : (cc.capWh > 0 ? cc.capWh : (cc.inster ? 49000 : 0)))
    property string autoText: !isNaN(cc.bmsWh) ? "the car reports " + cc.kwh(cc.bmsWh) + " kWh (battery management, CAN)"
                            : (cc.inster ? "49 kWh, the Inster default (not read from this car yet)"
                            : "not read from this car: NDG's default for it, else a 49 kWh estimate")
    function kwh(wh) { return wh > 0 ? (Math.round(wh / 100) / 10).toFixed(1).replace(/\.0$/, "") : "--" }
    // named sizes, this car's first (hub.sup.car = car type code, e.g. AX / CV1 / NE)
    property var sizes: {
        var all = [ { w: 42000, n: "Inster Standard", c: "AX" }, { w: 49000, n: "Inster Long Range", c: "AX" },
                    { w: 58000, n: "EV6 / Ioniq 5 Standard", c: "CV NE" }, { w: 63000, n: "Ioniq 5 Standard (2024)", c: "NE" },
                    { w: 70000, n: "Ioniq 5 LR 72.6 (70 usable)", c: "NE" },
                    { w: 74000, n: "EV6 Long Range (early)", c: "CV" }, { w: 77400, n: "EV6 / Ioniq 5 / 6 Long Range", c: "CV NE CE" },
                    { w: 84000, n: "Ioniq 5 / EV6 Long Range (2024)", c: "NE CV" }, { w: 53000, n: "Ioniq 6 Standard", c: "CE" },
                    { w: 39200, n: "Kona / Niro (first gen) 39", c: "OS DE" }, { w: 64000, n: "Kona / Niro 64", c: "OS DE SG2" },
                    { w: 48400, n: "Kona (second gen) Standard", c: "SX2" }, { w: 64800, n: "Kona (second gen) Long Range", c: "SX2" } ]
        var car = (cc.hub && cc.hub.sup && cc.hub.sup.car) ? String(cc.hub.sup.car) : ""
        var mine = function (x) { return car !== "" && x.c.split(" ").some(function (k) { return car.indexOf(k) === 0 }) }
        return all.filter(mine).concat(all.filter(function (x) { return !mine(x) }))
    }
    property real sizeH: 62 + (cc.sizeOpen ? 84 + 22 + Math.ceil(cc.sizes.length / 2) * 52 : 0)
    // NE-only thermal controls; settings are native pg.pick() choices, not
    // writes to the car or to the CAN bus. A different variant never adapts.
    property bool showThermal: !!(cc.hub && cc.hub.sup && String(cc.hub.sup.car || "").toUpperCase().indexOf("NE") === 0)
                               || cc.varName.indexOf("IONIQ 5 Long Range 72.6") >= 0
    function choice(k, def) { return cc.pg && cc.pg.set && cc.pg.set[k] !== undefined ? Number(cc.pg.set[k]) : def }
    property int thermalMode: choice("AA_EV_THERMAL", 1)
    property int thermalMinutes: choice("AA_EV_THERMAL_MIN", 0)
    property int thermalDrive: choice("AA_EV_THERMAL_DRIVE", 0)
    property int thermalHeater: choice("AA_EV_THERMAL_HEATER", 0)
    property int thermalAmbient: choice("AA_EV_THERMAL_AMB", 0)
    // extended Google energy-model fields (AA_EV_VEM / AA_EV_HEATPUMP; shim status file /tmp/ev_aa_vem.json)
    property int vemMode: choice("AA_EV_VEM", 1)
    property int vemHeatPump: choice("AA_EV_HEATPUMP", 0)
    property var vemData: ({})
    property real vemNow: 0
    property bool vemFresh: vemData.time > 0 && vemNow - vemData.time >= 0 && vemNow - vemData.time <= 20
    property bool vemMatches: vemFresh && vemData.level === vemMode
    property string vemStatus: vemMode === 0 ? (thermalOn && vemFresh && !vemMatches ? "Applying Off…" : "Off (selected)") : !thermalOn ? "Enable EV model first"
                    : !vemFresh ? "Waiting for AA model" : !vemMatches ? "Applying settings…"
                    : vemData.active !== 1 ? String(vemData.why || "not active for this car")
                    : vemMode === 2 ? "Live + experimental values sent" : "Live values sent"
    function vemVal(key, digits, unit) {
        var v = cc.vemData[key]
        return cc.vemMatches && cc.vemData.active === 1 && typeof v === "number" && isFinite(v) ? v.toFixed(digits) + unit : "--"
    }
    function vemText(key, unit) {
        var v = cc.vemData[key]
        return cc.vemMatches && cc.vemData.active === 1 && v !== undefined && v !== null && v !== "" ? String(v) + unit : "--"
    }
    property var thermalData: ({})
    property real thermalNow: 0
    property bool thermalFresh: thermalData.time > 0 && thermalNow - thermalData.time >= 0 && thermalNow - thermalData.time <= 20
    property bool thermalMatches: thermalFresh && thermalData.mode === thermalMode && thermalData.minutes === thermalMinutes
                                  && thermalData.drive_kw === thermalDrive && thermalData.heater_mode === thermalHeater
                                  && thermalData.ambient_setting === thermalAmbient
    property bool thermalReady: thermalMatches && thermalData.error === ""
    property bool thermalOn: !!(cc.pg && cc.pg.set && cc.pg.set.AA_EV_MODEL === 1)
    property bool thermalBusy: !!(cc.pg && cc.pg.pending)
    property real thermalH: showThermal ? thermalColumn.height + 16 : 0
    function thermalPick(key, val) { if (cc.pg && !cc.thermalBusy && cc.choice(key, -1) !== val) cc.pg.pick(key, val) }
    function ambientStep(delta) {
        // First move away from Auto uses the actual fresh CAN value if available,
        // otherwise 5 C as an editable scenario (not a measured temperature).
        var base = cc.thermalAmbient > 0 ? cc.thermalAmbient
                 : (cc.thermalFresh && cc.thermalData.ambient !== null && typeof cc.thermalData.ambient === "number"
                    ? Math.round(cc.thermalData.ambient) + 31 : 36)
        cc.thermalPick("AA_EV_THERMAL_AMB", Math.max(1, Math.min(76, base + delta)))
    }
    function thermalVal(key, digits, unit, ready) {
        var v = cc.thermalData[key]
        return ready && typeof v === "number" && isFinite(v) ? v.toFixed(digits) + unit : "--"
    }
    function tempPair(a, b, ready) {
        if (!ready || typeof cc.thermalData[a] !== "number" || typeof cc.thermalData[b] !== "number") return "--"
        return cc.thermalData[a].toFixed(1) + " / " + cc.thermalData[b].toFixed(1) + " °C"
    }
    property string thermalStatus: thermalMode === 0 ? (thermalOn && thermalFresh && !thermalMatches ? "Applying Off…" : "Off (selected)") : !thermalOn ? "Enable EV model first"
                    : !thermalFresh ? "Waiting for AA model" : !thermalMatches ? "Applying settings…"
                    : thermalData.error !== "" ? "Baseline (missing input)"
                    : thermalData.adjusted === 1 ? "Experimental tables sent"
                    : thermalMode === 2 ? "Baseline fallback" : "Diagnosis only"
    function refreshThermal() {
        cc.thermalNow = Date.now() / 1000
        if (!cc.pg || !cc.showThermal) return
        cc.pg.readFile("/tmp/ev_aa_thermal.json", function(t) {
            var j = null
            try { j = JSON.parse(t) } catch (e) { j = null }
            cc.thermalNow = Date.now() / 1000
            cc.thermalData = j && typeof j.time === "number" ? j : ({})
        })
    }
    function refreshVem() {
        cc.vemNow = Date.now() / 1000
        if (!cc.pg || !cc.showThermal) return
        cc.pg.readFile("/tmp/ev_aa_vem.json", function(t) {
            var j = null
            try { j = JSON.parse(t) } catch (e) { j = null }
            cc.vemNow = Date.now() / 1000
            cc.vemData = j && typeof j.time === "number" ? j : ({})
        })
    }
    function refreshEv() {
        if (!cc.pg) return
        cc.pg.readFile("/tmp/ev_aa_model.log", function(t) {
            if (t === "") { cc.evStatus = ""; return }
            var n = t.split("ENERGY MODEL SENT").length - 1; cc.evSent = n
            var m = t.match(/capacity \d+ Wh \(([^)]*)\)/g); if (m) { var lm = m[m.length - 1]; cc.capSrc = lm.replace(/^capacity \d+ Wh \(/, "").replace(/\)$/, ""); cc.capWh = parseInt(lm.replace(/^capacity /, ""), 10) || 0 }
            var c = t.lastIndexOf("charging curve SENT"), d = t.lastIndexOf("charging curve NOT sent"); if (c >= 0 || d >= 0) cc.curveSent = c > d ? 1 : 0
            if (c >= 0 && c > d) { var cl = t.substring(c + 21, t.indexOf("\n", c) < 0 ? t.length : t.indexOf("\n", c)); cc.curveName = cl.replace(/ \(.*$/, "") }
            var vi = t.lastIndexOf("variant: "); if (vi >= 0) { var vl = t.substring(vi + 9, t.indexOf("\n", vi) < 0 ? t.length : t.indexOf("\n", vi))
                var vb = vl.indexOf(" ["), ve = vl.indexOf("] (")
                if (vl.indexOf("none (") === 0) { cc.varName = "none"; cc.varTag = ""; cc.varWhy = vl.substring(6, vl.indexOf("); ") < 0 ? vl.length - 1 : vl.indexOf("); ")) }
                else if (vb > 0 && ve > vb) { cc.varName = vl.substring(0, vb); cc.varTag = vl.substring(vb + 2, ve); cc.varWhy = vl.substring(ve + 3, vl.length - 1) }
                else { cc.varName = vl; cc.varTag = ""; cc.varWhy = "" } }
            var k = t.lastIndexOf("car data: "); if (k >= 0) { var kl = t.substring(k + 10, t.indexOf("\n", k) < 0 ? t.length : t.indexOf("\n", k)); cc.carName = kl.replace(/ \(.*$/, "") }
            cc.evStatus = n > 0 ? "Sending to Maps"
                        : (t.indexOf("PHONE REQUESTED") >= 0 ? "Phone asked for it, sending"
                        : (t.indexOf("ARMED") >= 0 ? "Ready for the next phone connection"
                        : (t.indexOf("LOADED") >= 0 ? "Loaded" : "")))
        })
    }
    // the shim's reason, in plain words: "48999 Wh from car BMS via CAN is in its 45500..53000 Wh band" -> "battery 49.0 kWh (car's BMS) fits 45.5-53 kWh"
    function whyText(w) {
        var m = w.match(/^(\d+) Wh from (.*) is in its (\d+)\.\.(\d+) Wh band$/)
        if (m) return "battery " + (parseInt(m[1], 10) / 1000).toFixed(1) + " kWh (" + (m[2] === "EV_AA_CAPACITY_WH" ? "your setting" : "car's BMS") + ") fits " + (parseInt(m[3], 10) / 1000) + "-" + (parseInt(m[4], 10) / 1000) + " kWh"
        m = w.match(/^(\d+) Wh from (.*) is in no variant's band/)
        if (m) return "battery " + (parseInt(m[1], 10) / 1000).toFixed(1) + " kWh (" + (m[2] === "EV_AA_CAPACITY_WH" ? "your setting" : "car's BMS") + ") fits no known variant: no curve"
        if (w.indexOf("no battery size known: the default") === 0) return "battery size not read from the car: the default variant (set it below if wrong)"
        return w
    }
    Timer { interval: 6000; running: true; repeat: true; triggeredOnStart: true; onTriggered: { cc.refreshEv(); cc.refreshThermal(); cc.refreshVem() } }
    // ---------------- EV model ----------------
    NdgCard {
        width: cc.pg ? cc.pg.cw : 400; height: cc.height; title: "EV range in Google Maps"; note: "battery + charging model"
        accent: cc.evSent > 0
        help: "Sends Google Maps an energy model of the car (sensor 23): current charge, battery size and, where we have one, the charging curve, so Maps can plan charging stops and show arrival charge. The battery size comes from your setting, else the car's own battery-management message when it can be read, else NDG's car data (ev-model/cars.json). The size picks the variant (for example Inster 42 or 49 kWh): each has its own curve, weight and motor. Variant shows which one and why; unverified = from published specs, not checked on a car. A size no variant fits gets no curve, and Maps shows the charge time as unknown. Curves can be added or fixed by a pull request with a published source (ev-model README). It is offered when the phone connects."
        Text { x: 0; y: 0; width: parent.width - 100; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21; text: "Send battery + charging model to Maps" }
        NdgToggle { x: parent.width - 86; y: -8; on: cc.pg.set.AA_EV_MODEL === 1; onToggled: cc.pg.pick("AA_EV_MODEL", on ? 0 : 1) }
        Column { x: 0; y: 52; width: parent.width; spacing: 0
            NdgRow { label: "Status"; vsize: 20; valueColor: cc.evSent > 0 ? "#5BD17A" : "#F0F1F2"
                     value: cc.pg.set.AA_EV_MODEL === 1 ? (cc.evStatus !== "" ? cc.evStatus : "Starts with the next phone connection") : "Off"
                     detail: cc.evSent > 0 ? (cc.evSent + " updates sent this session") : "" }
            NdgRow { label: "Battery"; vsize: 20
                     value: (cc.hub && !isNaN(cc.hub.num("SoC")) ? cc.hub.num("SoC").toFixed(1) + " %" : "--") + " of " + (cc.capWh > 0 ? (cc.capWh / 1000).toFixed(1) : (cc.hub && !isNaN(cc.hub.num("CAPWH")) ? (cc.hub.num("CAPWH") / 1000).toFixed(1) : "49.0")) + " kWh"
                     src: "SoC from CAN (cluster value) · size: " + (cc.capSrc !== "" ? (cc.capSrc === "EV_AA_CAPACITY_WH" ? "your setting (below)" : cc.capSrc) : (cc.hub && !isNaN(cc.hub.num("CAPWH")) ? "car BMS via CAN" : "the Inster's 49 kWh (not read from this car)")) + (cc.carName !== "" ? " · car data: " + cc.carName : "") }
            NdgRow { label: "Variant"; vsize: 20; visible: cc.varName !== ""
                     value: cc.varName === "none" ? "none matches this battery" : cc.varName
                     valueColor: cc.varName === "none" ? "#D9A441" : (cc.varTag.indexOf("unverified") >= 0 ? "#E8C46A" : "#F0F1F2")
                     src: (cc.varTag !== "" ? cc.varTag + " · " : "") + cc.whyText(cc.varWhy) }
            NdgRow { label: "Charging curve"; vsize: 20
                     value: (cc.curveSent === 0 || (cc.curveSent < 0 && !cc.inster)) ? "not sent: none known for this car" : (cc.curveName !== "" ? cc.curveName : "EVKX Inster LR · 80 kW peak")
                     valueColor: (cc.curveSent === 0 || (cc.curveSent < 0 && !cc.inster)) ? "#D9A441" : "#F0F1F2"
                     src: (cc.curveSent === 1 || (cc.curveSent < 0 && cc.inster)) ? (cc.curveName === "" || cc.curveName.indexOf("Inster Long Range") >= 0 ? "10→80 % 31 min (DC) · 10.5 kW AC · 9 charger tables" : "from cars.json · 9 charger tables") : "Maps shows the charge time as unknown" } }
        // ---- battery size: one line, expands to the choices (collapsed when the car reports its own size) ----
        Item { x: 0; y: cc.pg.ch - 56; width: parent.width; height: cc.sizeH - 8
            Rectangle { x: 0; y: 0; width: parent.width; height: 1; color: "#2E3036" }
            Text { x: 0; y: 12; text: "Battery size"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
            Text { x: 150; y: 8; width: parent.width - 150 - 130; elide: Text.ElideRight; color: "#F0F1F2"; font.family: "HKMC_FONT_R"; font.pixelSize: 20
                   text: cc.kwh(cc.useWh) + " kWh" + (cc.capSet === 0 ? "  · Auto" : "  · your choice") }
            Text { x: 150; y: 34; width: parent.width - 150 - 130; elide: Text.ElideRight; font.family: "HKMC_FONT_R"; font.pixelSize: 14
                   color: cc.fromCar ? "#5BD17A" : (cc.capSet > 0 ? "#8A8F96" : "#D9A441")
                   text: cc.fromCar ? "read from the car" : (cc.capSet > 0 ? "set by you · Auto goes back to the car's value" : "⚠ not read from the car: please check") }
            Rectangle { anchors.right: parent.right; y: 6; width: 120; height: 42; radius: 12; color: "#2B2D33"; border.color: "#43464D"
                Text { anchors.centerIn: parent; text: cc.sizeOpen ? "Hide" : "Change"; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 17 }   // no ▴ / ▾: the car font lacks them (drawn as a box)
                MouseArea { anchors.fill: parent; onClicked: cc.sizeUser = cc.sizeOpen ? 0 : 1 } }
            Rectangle { visible: cc.sizeOpen; x: 0; y: 62; width: parent.width; height: 72; radius: 12
                color: cc.pg ? cc.pg.chip(cc.capSet === 0) : "#2B2D33"; border.color: cc.capSet === 0 ? "#4CAF62" : "#43464D"
                Text { x: 14; y: 10; text: "Auto (recommended)"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 19 }
                Text { x: 14; y: 40; width: parent.width - 28; elide: Text.ElideRight; text: "uses " + cc.autoText
                       color: "#C9CDD2"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
                MouseArea { anchors.fill: parent; onClicked: if (cc.pg) cc.pg.pick("AA_EV_CAP_WH", 0) } }
            Text { visible: cc.sizeOpen; x: 0; y: 142; text: "Or pick your car's battery (usable capacity):"; color: "#8A8F96"
                   font.family: "HKMC_FONT_R"; font.pixelSize: 14 }
            Grid { visible: cc.sizeOpen; x: 0; y: 166; columns: 2; spacing: 8
                Repeater { model: cc.sizes
                    Rectangle { width: (cc.pg.cw - 36 - 8) / 2; height: 44; radius: 12
                        color: cc.pg ? cc.pg.chip(cc.capSet === modelData.w) : "#2B2D33"; border.color: cc.capSet === modelData.w ? "#4CAF62" : "#43464D"
                        Text { x: 12; anchors.verticalCenter: parent.verticalCenter; width: parent.width - 24; elide: Text.ElideRight
                               color: "#F4F5F6"; font.family: "HKMC_FONT_R"; font.pixelSize: 16; text: cc.kwh(modelData.w) + " kWh · " + modelData.n }
                        MouseArea { anchors.fill: parent; onClicked: if (cc.pg) cc.pg.pick("AA_EV_CAP_WH", modelData.w) } } } }
        }
        // ---- experimental thermal forecast: persistent choices + fresh
        // read-only snapshot, appended below the size picker (also when open).
        Item {
            visible: cc.showThermal
            x: 0; y: (cc.pg ? cc.pg.ch : 280) - 56 + cc.sizeH
            width: parent.width; height: cc.thermalH
            Column {
                id: thermalColumn
                width: parent.width; spacing: 8
                Rectangle { width: parent.width; height: 1; color: "#2E3036" }
                Text { text: "Temperature-dependent charging"; width: parent.width; elide: Text.ElideRight
                       color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20 }
                Row {
                    width: parent.width; spacing: 6
                    Repeater {
                        model: [ { v: 0, t: "Off" }, { v: 1, t: "Diagnosis" }, { v: 2, t: "Active (beta)" } ]
                        Rectangle {
                            width: (thermalColumn.width - 12) / 3; height: 48; radius: 10
                            color: cc.pg ? cc.pg.chip(cc.thermalMode === modelData.v) : "#2B2D33"
                            border.color: cc.thermalMode === modelData.v ? "#4CAF62" : "#43464D"
                            opacity: cc.thermalBusy ? 0.6 : 1
                            Text { anchors.centerIn: parent; width: parent.width - 8; horizontalAlignment: Text.AlignHCenter; elide: Text.ElideRight
                                   color: "#F4F5F6"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; text: modelData.t }
                            MouseArea { anchors.fill: parent; enabled: !cc.thermalBusy; onClicked: cc.thermalPick("AA_EV_THERMAL", modelData.v) }
                        }
                    }
                }
                NdgRow { label: "Thermal status"; value: cc.thermalStatus; vsize: 18
                         valueColor: cc.thermalMatches && cc.thermalData.adjusted === 1 ? "#5BD17A" : "#D9A441" }
                Text {
                    visible: cc.thermalMode > 0 && cc.thermalMatches && cc.thermalData.error !== ""
                    width: parent.width; wrapMode: Text.WordWrap
                    color: "#D9A441"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
                    text: cc.thermalData.error === "disabled/no thermal profile" ? "Select the 70 kWh usable IONIQ 5 profile and enable its charging curve."
                          : String(cc.thermalData.error || "")
                }
                Column {
                    visible: cc.thermalMode > 0
                    width: parent.width; spacing: 8
                    Text { text: "Forecast scenario (not route ETA)"; width: parent.width; elide: Text.ElideRight
                           color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
                    Repeater {
                        model: [ { k: "AA_EV_THERMAL_MIN", label: "Time to charger", v: cc.thermalMinutes, max: 120, unit: " min" },
                                 { k: "AA_EV_THERMAL_DRIVE", label: "Avg. drive excl. heater", v: cc.thermalDrive, max: 60, unit: " kW" } ]
                        Item {
                            width: thermalColumn.width; height: 44
                            Text { anchors.left: parent.left; anchors.verticalCenter: parent.verticalCenter; width: parent.width - 176; elide: Text.ElideRight
                                   color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; text: modelData.label }
                            Row {
                                anchors.right: parent.right; spacing: 4
                                Rectangle { width: 44; height: 44; radius: 8; color: "#2B2D33"; border.color: "#43464D"
                                            opacity: modelData.v > 0 && !cc.thermalBusy ? 1 : 0.4
                                            Text { anchors.centerIn: parent; text: "-"; color: "#F4F5F6"; font.pixelSize: 24 }
                                            MouseArea { anchors.fill: parent; enabled: modelData.v > 0 && !cc.thermalBusy
                                                        onClicked: cc.thermalPick(modelData.k, Math.max(0, modelData.v - 5)) } }
                                Text { width: 76; height: 44; verticalAlignment: Text.AlignVCenter; horizontalAlignment: Text.AlignHCenter
                                       color: "#F4F5F6"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; text: modelData.v + modelData.unit }
                                Rectangle { width: 44; height: 44; radius: 8; color: "#2B2D33"; border.color: "#43464D"
                                            opacity: modelData.v < modelData.max && !cc.thermalBusy ? 1 : 0.4
                                            Text { anchors.centerIn: parent; text: "+"; color: "#F4F5F6"; font.pixelSize: 24 }
                                            MouseArea { anchors.fill: parent; enabled: modelData.v < modelData.max && !cc.thermalBusy
                                                        onClicked: cc.thermalPick(modelData.k, Math.min(modelData.max, modelData.v + 5)) } }
                            }
                        }
                    }
                    Text { text: "Heater assumption (no control)"; width: parent.width; elide: Text.ElideRight
                           color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
                    Row {
                        width: parent.width; spacing: 6
                        Repeater {
                            model: [ { v: 0, t: "Auto (CAN)" }, { v: 1, t: "Off" }, { v: 2, t: "On (4.7 kW)" } ]
                            Rectangle { width: (thermalColumn.width - 12) / 3; height: 44; radius: 8
                                        color: cc.pg ? cc.pg.chip(cc.thermalHeater === modelData.v) : "#2B2D33"
                                        border.color: cc.thermalHeater === modelData.v ? "#4CAF62" : "#43464D"; opacity: cc.thermalBusy ? 0.6 : 1
                                        Text { anchors.centerIn: parent; width: parent.width - 6; elide: Text.ElideRight; horizontalAlignment: Text.AlignHCenter
                                               color: "#F4F5F6"; font.family: "HKMC_FONT_R"; font.pixelSize: 16; text: modelData.t }
                                        MouseArea { anchors.fill: parent; enabled: !cc.thermalBusy; onClicked: cc.thermalPick("AA_EV_THERMAL_HEATER", modelData.v) } }
                        }
                    }
                    Text { text: "Outside temperature (scenario)"; width: parent.width; elide: Text.ElideRight
                           color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
                    Row {
                        width: parent.width; spacing: 6
                        Rectangle { width: 76; height: 44; radius: 8; color: cc.pg ? cc.pg.chip(cc.thermalAmbient === 0) : "#2B2D33"
                                    border.color: cc.thermalAmbient === 0 ? "#4CAF62" : "#43464D"; opacity: cc.thermalBusy ? 0.6 : 1
                                    Text { anchors.centerIn: parent; text: "Auto"; color: "#F4F5F6"; font.pixelSize: 18 }
                                    MouseArea { anchors.fill: parent; enabled: !cc.thermalBusy; onClicked: cc.thermalPick("AA_EV_THERMAL_AMB", 0) } }
                        Rectangle { width: 44; height: 44; radius: 8; color: "#2B2D33"; border.color: "#43464D"
                                    opacity: cc.thermalAmbient !== 1 && !cc.thermalBusy ? 1 : 0.4
                                    Text { anchors.centerIn: parent; text: "-"; color: "#F4F5F6"; font.pixelSize: 24 }
                                    MouseArea { anchors.fill: parent; enabled: cc.thermalAmbient !== 1 && !cc.thermalBusy; onClicked: cc.ambientStep(-1) } }
                        Text { width: thermalColumn.width - 182; height: 44; verticalAlignment: Text.AlignVCenter; horizontalAlignment: Text.AlignHCenter
                               elide: Text.ElideRight; color: "#F4F5F6"; font.family: "HKMC_FONT_R"; font.pixelSize: 18
                               text: cc.thermalAmbient === 0 ? "CAN" : (cc.thermalAmbient - 31) + " °C" }
                        Rectangle { width: 44; height: 44; radius: 8; color: "#2B2D33"; border.color: "#43464D"
                                    opacity: cc.thermalAmbient !== 76 && !cc.thermalBusy ? 1 : 0.4
                                    Text { anchors.centerIn: parent; text: "+"; color: "#F4F5F6"; font.pixelSize: 24 }
                                    MouseArea { anchors.fill: parent; enabled: cc.thermalAmbient !== 76 && !cc.thermalBusy; onClicked: cc.ambientStep(1) } }
                    }
                    NdgRow { label: "Battery min / max"; vsize: 18; value: cc.tempPair("tmin", "tmax", cc.thermalFresh && cc.thermalOn) }
                    NdgRow { label: "Outside (used)"; vsize: 18; value: cc.thermalVal("ambient", 1, " °C", cc.thermalMatches && cc.thermalOn)
                             src: cc.thermalMatches && cc.thermalData.ambient !== null ? String(cc.thermalData.ambient_source || "") : "" }
                    NdgRow { label: "Heater (measured)"; vsize: 18; value: cc.thermalVal("heater_kw", 1, " kW", cc.thermalFresh && cc.thermalOn) }
                    Rectangle { width: parent.width; height: 1; color: "#2E3036" }
                    NdgRow { label: "Arrival min / max"; vsize: 18; value: cc.tempPair("arrival_min", "arrival_max", cc.thermalReady && cc.thermalOn) }
                    NdgRow { label: "Arrival charge"; vsize: 18; value: cc.thermalVal("arrival_soc", 1, " %", cc.thermalReady && cc.thermalOn) }
                    NdgRow { label: "Heater energy"; vsize: 18; value: cc.thermalVal("heater_kwh", 2, " kWh", cc.thermalReady && cc.thermalOn) }
                    NdgRow { label: "DC350 to 80%"; vsize: 18; value: cc.thermalVal("dc350_to80_min", 1, " min", cc.thermalReady && cc.thermalOn) }
                }
                // ---- extended Maps data: measured values the car reports, sent next to the model; no CAN writes
                Rectangle { width: parent.width; height: 1; color: "#2E3036" }
                Text { text: "Extended Maps data"; width: parent.width; elide: Text.ElideRight
                       color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20 }
                Row {
                    width: parent.width; spacing: 6
                    Repeater {
                        model: [ { v: 0, t: "Off" }, { v: 1, t: "Live" }, { v: 2, t: "Extended (beta)" } ]
                        Rectangle {
                            width: (thermalColumn.width - 12) / 3; height: 48; radius: 10
                            color: cc.pg ? cc.pg.chip(cc.vemMode === modelData.v) : "#2B2D33"
                            border.color: cc.vemMode === modelData.v ? "#4CAF62" : "#43464D"
                            opacity: cc.thermalBusy ? 0.6 : 1
                            Text { anchors.centerIn: parent; width: parent.width - 8; horizontalAlignment: Text.AlignHCenter; elide: Text.ElideRight
                                   color: "#F4F5F6"; font.family: "HKMC_FONT_R"; font.pixelSize: 17; text: modelData.t }
                            MouseArea { anchors.fill: parent; enabled: !cc.thermalBusy; onClicked: cc.thermalPick("AA_EV_VEM", modelData.v) }
                        }
                    }
                }
                NdgRow { label: "Maps data status"; vsize: 18; value: cc.vemStatus
                         valueColor: cc.vemMatches && cc.vemData.active === 1 ? "#5BD17A" : "#D9A441" }
                Column {
                    visible: cc.vemMode > 0
                    width: parent.width; spacing: 8
                    Text { text: "Heat pump reported to Maps"; width: parent.width; elide: Text.ElideRight
                           color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
                    Row {
                        width: parent.width; spacing: 6
                        Repeater {
                            model: [ { v: 0, t: "Car profile" }, { v: 1, t: "Not fitted" }, { v: 2, t: "Fitted" } ]
                            Rectangle { width: (thermalColumn.width - 12) / 3; height: 44; radius: 8
                                        color: cc.pg ? cc.pg.chip(cc.vemHeatPump === modelData.v) : "#2B2D33"
                                        border.color: cc.vemHeatPump === modelData.v ? "#4CAF62" : "#43464D"; opacity: cc.thermalBusy ? 0.6 : 1
                                        Text { anchors.centerIn: parent; width: parent.width - 6; elide: Text.ElideRight; horizontalAlignment: Text.AlignHCenter
                                               color: "#F4F5F6"; font.family: "HKMC_FONT_R"; font.pixelSize: 16; text: modelData.t }
                                        MouseArea { anchors.fill: parent; enabled: !cc.thermalBusy; onClicked: cc.thermalPick("AA_EV_HEATPUMP", modelData.v) } }
                        }
                    }
                    NdgRow { label: "Outside to Maps"; vsize: 18; value: cc.vemVal("outside_c", 1, " °C"); src: cc.vemMatches ? String(cc.vemData.outside_source || "") : "" }
                    NdgRow { label: "Battery temp to Maps"; vsize: 18; value: cc.vemVal("battery_c", 1, " °C"); src: cc.vemMatches && cc.vemData.battery_c !== null ? "coldest cell" : "" }
                    NdgRow { label: "A/C to Maps"; vsize: 18; value: cc.vemText("hvac", "") }
                    NdgRow { label: "Heat pump to Maps"; vsize: 18; src: cc.vemMatches ? String(cc.vemData.heat_pump_source || "") : ""
                             value: !cc.vemMatches || cc.vemData.active !== 1 ? "--" : cc.vemData.heat_pump === 1 ? "fitted" : cc.vemData.heat_pump === 0 ? "not fitted" : "unknown" }
                    NdgRow { label: "Auxiliary drain to Maps"; vsize: 18; value: cc.vemVal("aux_w", 0, " W")
                             src: cc.vemMatches && cc.vemData.aux_w !== null ? "A/C + 12 V" + (cc.vemData.heater_counted === 1 ? " + battery heater" : "") : "" }
                    Column {
                        visible: cc.vemMode === 2
                        width: parent.width; spacing: 8
                        NdgRow { label: "Cold road load"; vsize: 18; value: cc.vemVal("road_a_add", 0, " N") }
                        NdgRow { label: "Charging curves by temp."; vsize: 18; value: !cc.vemMatches || cc.vemData.active !== 1 ? "--" : cc.vemData.temp_tables === 1 ? "sent" : "not sent"
                                 src: cc.vemMatches && cc.vemData.notes ? String(cc.vemData.notes) : "" }
                        NdgRow { label: "Preconditioning data"; vsize: 18; value: !cc.vemMatches || cc.vemData.active !== 1 ? "--" : cc.vemData.precond === 1 ? "sent" : "not sent" }
                        NdgRow { label: "Charging time"; vsize: 18; value: !cc.vemMatches || cc.vemData.active !== 1 ? "--" : cc.vemData.charge_time === 1 ? "sent (unverified)" : "not sent" }
                    }
                    Text { width: parent.width; wrapMode: Text.WordWrap; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 14
                           text: "Read-only: nothing is written to the car. Sent with the model; whether Maps uses a value is not confirmed." }
                }
            }
        }
    }

}
