import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import Quickshell.Bluetooth
import Quickshell.Services.Pipewire
import qs.Ui
import qs.Commons
import "Model.js" as Model

Panel {
  id: root
  moduleName: "core.bluetooth"
  ipcTarget: "core.bluetooth"
  // manageIpc: false so this panel can own the single IpcHandler the target
  // permits — needed for the toggleBluetooth method below.
  manageIpc: false

  // Address -> "connecting" | "disconnecting" | "forgetting".
  // The actual Bluetooth sequencing lives in bin/wh01s17-bluetooth-device;
  // this map only keeps the panel responsive while BlueZ catches up.
  property var pendingActions: ({})

  readonly property var adapter: Bluetooth.defaultAdapter

  // True while this instance owes BlueZ a StopDiscovery: set when it starts
  // discovery (or opens onto a session already running) and cleared once
  // discovery is confirmed down after close. Ownership, not state — BlueZ's
  // Discovering property also reflects sessions other clients hold, which are
  // never this panel's to stop.
  property bool owesDiscoveryStop: false
  readonly property var devices: Bluetooth.devices ? Bluetooth.devices.values : []
  readonly property var pipewireNodes: Pipewire.nodes ? Pipewire.nodes.values : []

  // Cada dispositivo tiene su propio temporizador para el último error.
  property var failures: ({})
  readonly property bool connecting: Model.hasAction(pendingActions, "connecting")

  // An inquiry keeps the radio from answering phones that look for this
  // machine, and from paging the device being connected, so the scan gives way
  // to both.
  readonly property bool visibleToOthers: !!adapter && adapter.enabled && adapter.discoverable
  readonly property bool scanWanted: opened && !!adapter && adapter.enabled && !visibleToOthers && !connecting

  // When the current visibility ends, or 0 when something else started it.
  property double visibleUntil: 0
  property double now: 0
  // Set on the instance whose button made the adapter visible. bt-agent accepts
  // every pairing in that window, so that instance reports what came in.
  property bool watchingPairings: false
  property var pairedBefore: []
  readonly property var pairedNow: Model.pairedAddresses(devices)
  property string newDeviceAddress: ""
  // { address, label, fromDevice, trusted } between forgetting a device to pair
  // it again and the new pairing.
  property var repairing: null
  property bool repairReady: false

  property string expandedAddress: ""
  property var deviceStatus: null

  // "reset", or the address about to be paired again: both drop connections
  // and ask for a second click.
  property string confirming: ""
  readonly property bool resetting: resetProc.running
  property bool resetFailed: false

  // Seconds scanning without hearing a single device. An adapter whose firmware
  // hung stays there forever while it still reports itself powered.
  property int silentSeconds: 0
  readonly property bool seemsStuck: silentSeconds >= 20

  property var pendingAudioOutputDevice: null
  property int pendingAudioOutputAttempts: 0

  function deviceLabel(device) {
    return Model.deviceLabel(device)
  }

  function isUuidLike(value) {
    return Model.isUuidLike(value)
  }

  function isAddressLike(value) {
    return Model.isAddressLike(value)
  }

  function hasHumanName(device) {
    return Model.hasHumanName(device)
  }

  readonly property var deviceGroups: Model.deviceLists(devices)
  readonly property var connectedDevices: deviceGroups.connected || []
  readonly property var knownDevices: deviceGroups.known || []
  readonly property var discoveredDevices: deviceGroups.discovered || []

  readonly property string icon: {
    if (!adapter) return ""
    if (!adapter.enabled) return "󰂲"
    if (connectedDevices.length > 0) return "󰂱"
    return "󰂯"
  }

  property int phraseIndex: 0
  readonly property var activePhrases: [
    "Untangling wires",
    "Streaming vikings",
    "Pairing mysteries",
    "Herding headsets",
    "Taming radios",
    "Summoning speakers",
    "Wrangling codecs",
    "Polishing packets"
  ]
  readonly property bool rotatingPhrases: adapter && adapter.enabled
  readonly property string heroStatusText: {
    if (!adapter) return "No adapter"
    if (resetting) return "Restarting adapter"
    if (!adapter.enabled) return "Turned Off"
    return activePhrases[phraseIndex % activePhrases.length]
  }

  // Single cursor model shared by keyboard and mouse. Sections:
  //   "connected"  — currently connected devices; Enter disconnects.
  //   "known"      — remembered devices; Enter connects.
  //   "discovered" — unremembered devices visible while scanning; Enter connects.
  // Visuals always come from CursorSurface (hasCursor / current),
  // never from containsMouse. Mouse hover updates root cursor state too,
  // guaranteeing one highlight on screen.
  property string focusSection: "connected"
  property int selectedIndex: 0
  // Action under the cursor in the selected row, walked with h/l: -1 is the
  // row itself, then details and forget, and trust and pair again while the
  // details are open.
  property int rowAction: -1
  readonly property bool actionFocused: rowAction >= 0
  property bool cursorActive: false

  // Stable identity for the focused device. Devices move between sections as
  // they connect, disconnect, pair, or get forgotten, so follow the BlueZ
  // address across section changes instead of preserving a stale row index.
  property string focusedDeviceAddress: ""

  // "header" is a virtual section for the hero Bluetooth on/off toggle; it
  // sits above the device sections so the adapter can be toggled by keyboard
  // even when it is off and no device rows exist.
  // Header actions, walked with h/l: the rescan button (while the adapter is
  // on) and the power switch.
  property int headerIndex: 0
  // Held from a manual rescan until BlueZ reports discovery back up.
  property bool rescanning: false
  readonly property bool canRescan: !!adapter && adapter.enabled
  readonly property int rescanHeaderIndex: canRescan ? 0 : -1
  readonly property int toggleHeaderIndex: canRescan ? 1 : 0
  readonly property bool rescanHeaderHasCursor: cursorActive && focusSection === "header" && headerIndex === rescanHeaderIndex
  readonly property bool headerHasCursor: cursorActive && focusSection === "header" && headerIndex === toggleHeaderIndex

  // "tools" is the other virtual section: visibility and adapter reset.
  property int toolIndex: 0
  readonly property bool toolsAvailable: !!adapter && adapter.enabled && !resetting
  readonly property string toggleHint: root.adapter && root.adapter.enabled ? "Turn Bluetooth off" : "Turn Bluetooth on"

  readonly property color hoverFill: bar
    ? Style.hoverFillFor(bar.foreground, Colors.accent)
    : "transparent"
  readonly property color selectedFill: bar
    ? Style.selectedFillFor(bar.foreground, Colors.accent)
    : "transparent"

  function sectionCount(section) {
    if (section === "connected") return connectedDevices.length
    if (section === "known") return knownDevices.length
    if (section === "discovered") return discoveredDevices.length
    return 0
  }

  function sectionVisible(section) {
    if (section === "connected") return connectedDevices.length > 0
    if (section === "known") return knownDevices.length > 0
    if (section === "discovered") return showDiscovered && discoveredDevices.length > 0
    return false
  }

  readonly property var visibleSections: {
    return Model.visibleSections(deviceGroups, showDiscovered)
  }

  // Connecting pauses the scan, and must not take the row away with it.
  readonly property bool showDiscovered: !!adapter && (adapter.discovering || connecting)

  function devicesForSection(section) {
    return Model.sectionDevices(deviceGroups, section)
  }

  // The scrollable half of the panel — remembered devices, then whatever the
  // scan turned up — flattened into one model so a ListView can own the
  // viewport. Each entry carries the section it came from, which is what lets
  // the delegate and the cursor keep working in section-relative terms.
  readonly property var scrollRows: {
    var rows = []
    for (var k = 0; k < knownDevices.length; k++)
      rows.push({ dev: Model.deviceRow(knownDevices[k]), section: "known", indexInSection: k })
    if (sectionVisible("discovered"))
      for (var d = 0; d < discoveredDevices.length; d++)
        rows.push({ dev: Model.deviceRow(discoveredDevices[d]), section: "discovered", indexInSection: d })
    return rows
  }

  // Connected devices render above the scroll area; same primitives-only
  // projection so those delegates never hold Device QObject wrappers either.
  readonly property var connectedRows: {
    var rows = []
    for (var i = 0; i < connectedDevices.length; i++)
      rows.push(Model.deviceRow(connectedDevices[i]))
    return rows
  }

  // Live BlueZ device behind a row. Rows carry primitives only, so actions
  // resolve the backend object here rather than holding a wrapper that can
  // dangle mid-incubation. `devices` is already the raw device array (see the
  // property declaration), so it is iterated directly.
  function deviceFor(row) {
    return row && row.dev ? deviceByAddress(row.dev.address || "") : null
  }

  function deviceByAddress(addr) {
    var devs = devices || []
    for (var i = 0; i < devs.length; i++) {
      if ((devs[i].address || "") === addr) return devs[i]
    }
    return null
  }

  // Flat position of the keyboard cursor, or -1 while it sits on the hero or
  // in the connected list (both of which live outside the scroll area).
  readonly property int scrollRowIndex: {
    if (focusSection !== "known" && focusSection !== "discovered") return -1
    for (var i = 0; i < scrollRows.length; i++)
      if (scrollRows[i].section === focusSection && scrollRows[i].indexInSection === selectedIndex) return i
    return -1
  }

  // A row opens a section when it is the first of its kind in the flat list.
  function scrollSectionTitle(index) {
    var rows = scrollRows
    if (index < 0 || index >= rows.length) return ""
    if (index > 0 && rows[index - 1].section === rows[index].section) return ""
    return rows[index].section === "known" ? "PAIRED" : "AVAILABLE"
  }

  function audioSinks() {
    var sinks = []
    for (var i = 0; i < pipewireNodes.length; i++) {
      var node = pipewireNodes[i]
      if (node && node.isSink && !node.isStream) sinks.push(node)
    }
    return sinks
  }

  function bluetoothAudioSink(device) {
    var sinks = audioSinks()
    for (var i = 0; i < sinks.length; i++) {
      if (Model.bluetoothSinkMatchesDevice(sinks[i], device)) return sinks[i]
    }
    return null
  }

  function setDefaultAudioSink(sink) {
    if (!sink) return
    Pipewire.preferredDefaultAudioSink = sink
    if (sink.id !== undefined && sink.name) {
      Quickshell.execDetached([
        "wh01s17-audio-output-set-default",
        String(sink.id),
        String(sink.name)
      ])
    }
  }

  function scheduleAudioOutputSwitch(device) {
    pendingAudioOutputDevice = {
      address: device && device.address ? device.address : "",
      name: device && device.name ? device.name : "",
      deviceName: device && device.deviceName ? device.deviceName : ""
    }
    pendingAudioOutputAttempts = 0
    audioSwitchTimer.restart()
  }

  function switchPendingAudioOutput() {
    if (!pendingAudioOutputDevice) return

    var sink = bluetoothAudioSink(pendingAudioOutputDevice)
    if (sink) {
      setDefaultAudioSink(sink)
      pendingAudioOutputDevice = null
      audioSwitchTimer.stop()
      return
    }

    pendingAudioOutputAttempts += 1
    if (pendingAudioOutputAttempts >= 8) {
      pendingAudioOutputDevice = null
      return
    }
    audioSwitchTimer.restart()
  }

  function deviceAt(section, index) {
    var list = devicesForSection(section)
    return index >= 0 && index < list.length ? list[index] : null
  }

  function cloneMap(map) {
    return Model.cloneMap(map)
  }

  function pendingAction(address) {
    return Model.pendingAction(pendingActions, address)
  }

  function setPendingAction(address, action) {
    if (!address) return
    pendingActions = Model.withPendingAction(pendingActions, address, action)
    if (action) pendingTimeout.restart()
  }

  function deviceCommand(action, address) {
    return ["wh01s17-bluetooth-device", action, address]
  }

  function runDeviceAction(device, action, pending) {
    if (!device || !device.address) return
    setFailure(device.address, 0)
    setPendingAction(device.address, pending)
    var process = actionProcess.createObject(root, { action: action, address: device.address })
    process.running = true
  }

  function setFailure(address, code) {
    if (!address || (code && !opened)) return
    var failure = code ? failureTimeout.createObject(root, { address: address, code: code }) : null
    failures = Model.withPendingAction(failures, address, failure)
  }

  // Success is left to syncPendingActions, which waits for BlueZ to report it.
  function finishDeviceAction(action, address, code) {
    if (action === "forget") {
      if (!repairing || repairing.address !== address) return
      if (code === 0) startRepair()
      else repairing = null
      return
    }
    if (code === 0) return
    setPendingAction(address, "")
    var device = deviceByAddress(address)
    if (!device || !device.connected) setFailure(address, code)
  }

  function runRowAction(device, action) {
    if (!device) return
    if (action === 0) expandedAddress = expandedAddress === device.address ? "" : device.address
    else if (action === 1) forgetDevice(device)
    else if (action === 2) device.trusted = !device.trusted
    else if (action === 3) repairDevice(device)
  }

  function confirmed(key) {
    var again = confirming === key
    confirming = again ? "" : key
    if (!again) confirmTimeout.restart()
    return again
  }

  function setVisibility(on) {
    if (!adapter || !adapter.enabled) return
    if (!on) { adapter.discoverable = false; return }
    newDeviceAddress = ""
    pairedBefore = pairedNow
    watchingPairings = true
    if (!adapter.pairable) adapter.pairable = true
    if (adapter.discovering) { owesDiscoveryStop = true; adapter.discovering = false }
    adapter.discoverable = true
  }

  function toggleVisibility() {
    if (toolsAvailable) setVisibility(!visibleToOthers)
  }

  function resetAdapter() {
    if (!toolsAvailable) return
    if (connectedDevices.length > 0 && !confirmed("reset")) return
    resetFailed = false
    silentSeconds = 0
    failures = ({})
    resetProc.running = true
  }

  // Forget, then wait for the new pairing: a phone finds this machine, anything
  // else has to show up in the scan.
  function repairDevice(device) {
    if (!device || !device.address || !confirmed(device.address)) return
    repairReady = false
    repairing = {
      address: device.address,
      label: deviceLabel(device) || device.address,
      fromDevice: Model.pairsFromDevice(device.icon),
      trusted: !!device.trusted
    }
    expandedAddress = ""
    forgetDevice(device)
  }

  function startRepair() {
    repairReady = true
    if (repairing.fromDevice) setVisibility(true)
  }

  function cancelRepair() {
    if (repairing && repairing.fromDevice) setVisibility(false)
    repairing = null
  }

  onPairedNowChanged: {
    var added = Model.difference(pairedNow, pairedBefore)
    pairedBefore = pairedNow
    for (var i = 0; i < added.length; i++) reportPairing(added[i])
  }

  function reportPairing(address) {
    var expected = repairing && repairing.address === address
    var wasTrusted = expected && repairing.trusted
    if (expected) repairing = null
    if (!watchingPairings) return

    // One pairing per window: nobody else gets in on the same one.
    watchingPairings = false
    setVisibility(false)
    var device = deviceByAddress(address)
    if (wasTrusted && device) { device.trusted = true; return }
    newDeviceAddress = address
    if (!opened && !openSibling())
      Quickshell.execDetached(["wh01s17-notification-send", "-g", "󰂯", "Bluetooth: new device paired",
        (deviceLabel(device) || address) + ". Open the Bluetooth panel to trust or remove it."])
  }

  function answerNewDevice(trust) {
    var device = deviceByAddress(newDeviceAddress)
    newDeviceAddress = ""
    if (!device) return
    if (trust) device.trusted = true
    else forgetDevice(device)
  }

  function refreshDeviceStatus() {
    if (expandedAddress === "" || statusProc.running) return
    statusProc.command = deviceCommand("status", expandedAddress)
    statusProc.running = true
  }

  onExpandedAddressChanged: {
    deviceStatus = null
    if (rowAction > 1) rowAction = -1
  }

  onVisibleToOthersChanged: {
    now = Date.now()
    visibleUntil = visibleToOthers && adapter.discoverableTimeout > 0
      ? now + adapter.discoverableTimeout * 1000 : 0
    if (!visibleToOthers && repairing && repairing.fromDevice && repairReady) repairing = null
  }

  // One line at a time, the most pressing first.
  readonly property var notice: {
    if (newDeviceAddress !== "")
      return { kind: "new", text: "“" + (deviceLabel(deviceByAddress(newDeviceAddress)) || newDeviceAddress)
        + "” just paired with this computer. Was it you?" }
    if (resetting) return { kind: "busy", text: "Restarting the adapter…" }
    if (resetFailed) return { kind: "stuck", text: "The adapter did not come back. Shut the computer down completely and turn it on again." }
    if (visibleToOthers) {
      var lines = "Visible as “" + adapter.name + "”"
        + (visibleUntil > 0 ? " · " + Model.remainingText(visibleUntil - now) : "")
      if (repairing) lines += "\nOn “" + repairing.label + "”: forget “" + adapter.name
        + "”, open the app you want to use (keyboard, for example) and pair from there."
      else lines += "\nLook for it on the other device. Whoever pairs first gets in."
      return { kind: "visible", text: lines }
    }
    if (repairing && repairReady && !repairing.fromDevice)
      return { kind: "repair", text: "Put “" + repairing.label + "” in pairing mode, then pick it under AVAILABLE." }
    if (seemsStuck) return { kind: "stuck", text: "No device heard so far. If there are some nearby, the adapter may be stuck." }
    return null
  }

  function connectDevice(device) {
    if (!device || device.connected) return
    if (device.paired || device.bonded || device.trusted) runDeviceAction(device, "connect", "connecting")
    else runDeviceAction(device, "pair", "connecting")
  }

  function disconnectDevice(device) {
    if (!device || !device.address) return
    if (!device.connected) return
    setPendingAction(device.address, "disconnecting")
    if (device.disconnect) device.disconnect()
    Quickshell.execDetached(deviceCommand("disconnect", device.address))
  }

  function forgetDevice(device) {
    if (!device || !device.address) return
    if (expandedAddress === device.address) expandedAddress = ""
    runDeviceAction(device, "forget", "forgetting")
  }

  function syncPendingActions() {
    var next = cloneMap(pendingActions)
    var changed = false

    for (var address in next) {
      var action = next[address]
      var found = null

      for (var i = 0; i < devices.length; i++) {
        var d = devices[i]
        if (d && d.address === address) {
          found = d
          break
        }
      }

      if (found && found.connected && failures[address]) setFailure(address, 0)

      var finishedConnecting = action === "connecting" && found && found.connected
      if (finishedConnecting
          || (action === "disconnecting" && found && !found.connected)
          || (action === "forgetting" && (!found || (!found.paired && !found.bonded && !found.trusted)))) {
        if (finishedConnecting) scheduleAudioOutputSwitch(found)
        delete next[address]
        changed = true
      }
    }

    if (changed) pendingActions = next
  }

  // j/k navigates the hero toggle ("header") and the device sections
  // row-by-row.
  function moveCursor(delta) {
    var sections = visibleSections
    if (focusSection === "header") {
      headerIndex = toggleHeaderIndex
      if (delta > 0 && toolsAvailable) { focusSection = "tools"; toolIndex = 0; return }
    }
    if (focusSection === "header" || focusSection === "tools") {
      if (delta > 0 && sections && sections.length > 0) {
        focusSection = sections[0]; selectedIndex = 0; rowAction = -1
      } else if (delta < 0) {
        focusSection = "header"; headerIndex = toggleHeaderIndex
      }
      return
    }
    if (!sections || sections.length === 0) { focusSection = "header"; headerIndex = toggleHeaderIndex; rowAction = -1; return }
    var sIdx = sections.indexOf(focusSection)
    if (sIdx < 0) { focusSection = sections[0]; selectedIndex = 0; rowAction = -1; return }

    var idx = selectedIndex
    var max = sectionCount(focusSection) - 1

    if (delta > 0) {
      if (idx < max) { selectedIndex = idx + 1; rowAction = -1; return }
      if (sIdx < sections.length - 1) {
        focusSection = sections[sIdx + 1]
        selectedIndex = 0
        rowAction = -1
      }
    } else {
      if (idx > 0) { selectedIndex = idx - 1; rowAction = -1; return }
      if (sIdx > 0) {
        focusSection = sections[sIdx - 1]
        selectedIndex = sectionCount(focusSection) - 1
        rowAction = -1
      } else {
        focusSection = toolsAvailable ? "tools" : "header"
        headerIndex = toggleHeaderIndex; toolIndex = 0; rowAction = -1
      }
    }
  }

  function setToolCursor(index) {
    cursorActive = true
    focusSection = "tools"
    toolIndex = index
    rowAction = -1
  }

  onToolsAvailableChanged: if (!toolsAvailable && focusSection === "tools") {
    focusSection = "header"
    headerIndex = toggleHeaderIndex
  }

  function setHeaderCursor(index) {
    cursorActive = true
    focusSection = "header"
    headerIndex = index
    rowAction = -1
  }

  function moveCursorH(delta) {
    if (!cursorActive) { cursorActive = true; return }
    if (focusSection === "header") {
      if (delta < 0 && rescanHeaderIndex >= 0) headerIndex = rescanHeaderIndex
      else if (delta > 0) headerIndex = toggleHeaderIndex
      return
    }
    if (focusSection === "tools") { toolIndex = delta > 0 ? 1 : 0; return }
    if (focusSection !== "known" && focusSection !== "connected") return
    var dev = deviceAt(focusSection, selectedIndex)
    if (!dev || !dev.address) return
    var last = dev.address === expandedAddress ? 3 : 1
    rowAction = Math.max(-1, Math.min(last, rowAction + delta))
  }

  function activateCursor() {
    if (focusSection === "header") {
      if (headerIndex === rescanHeaderIndex) rescan()
      else toggleBluetooth()
      return
    }
    if (focusSection === "tools") {
      if (toolIndex === 0) toggleVisibility()
      else resetAdapter()
      return
    }
    if (actionFocused) {
      runRowAction(deviceAt(focusSection, selectedIndex), rowAction)
      return
    }

    if (focusSection === "connected" || focusSection === "known") {
      var dev = deviceAt(focusSection, selectedIndex)
      if (!dev) return
      if (dev.connected) disconnectDevice(dev)
      else connectDevice(dev)
      return
    }
    if (focusSection === "discovered") {
      var d = discoveredDevices[selectedIndex]
      if (!d) return
      connectDevice(d)
    }
  }

  // 'x' forgets remembered devices. For connected devices this first
  // disconnects, then removes the BlueZ pairing record via wh01s17-bluetooth-device.
  function deleteSelected() {
    if (focusSection !== "known" && focusSection !== "connected") return
    var dev = deviceAt(focusSection, selectedIndex)
    if (!dev) return
    forgetDevice(dev)
  }

  // Stopping discovery is enough: once BlueZ confirms it down, discoveryRetry
  // starts a fresh session on its own.
  function rescan() {
    if (!canRescan || rescanning) return
    // Searching ends the visibility; discoveryRetry takes it from there.
    if (visibleToOthers) { rescanning = true; setVisibility(false); return }
    if (!adapter.discovering) return
    rescanning = true
    owesDiscoveryStop = true
    adapter.discovering = false
  }

  onCanRescanChanged: {
    if (!canRescan) rescanning = false
    if (focusSection === "header") headerIndex = toggleHeaderIndex
  }

  onOpenedChanged: {
    if (!opened) {
      rescanning = false
      expandedAddress = ""
      confirming = ""
      silentSeconds = 0
      resetFailed = false
      failures = ({})
      if (repairing && !repairing.fromDevice) repairing = null
    }
    if (opened) {
      // Adopt a discovery session that is already running — a popout handoff
      // from another monitor, or one leaked by an instance that could not
      // finish its own stop — so this close settles it either way.
      if (adapter !== null && adapter.discovering) owesDiscoveryStop = true
      if (connectedDevices.length > 0) { focusSection = "connected"; selectedIndex = 0 }
      else if (knownDevices.length > 0) { focusSection = "known"; selectedIndex = 0 }
      else if (discoveredDevices.length > 0) { focusSection = "discovered"; selectedIndex = 0 }
      else { focusSection = "header"; headerIndex = toggleHeaderIndex }
      rowAction = -1
      cursorActive = false
    }
  }

  // Another per-monitor instance of this widget whose panel is open, if any.
  // All instances share the default adapter, and switching the popout to a
  // different monitor closes one instance as it opens the next, so the
  // closing side has to leave the scan alone for the side still on screen.
  function openSibling() {
    if (!bar || typeof bar.moduleWidgets !== "function") return null
    var items = bar.moduleWidgets(moduleName)
    for (var i = 0; i < items.length; i++) {
      if (items[i] && items[i] !== root && items[i].opened === true) return items[i]
    }
    return null
  }

  function updateFocusedAddress() {
    var d = deviceAt(focusSection, selectedIndex)
    focusedDeviceAddress = d ? (d.address || "") : ""
  }

  function reselectFocusedDevice() {
    if (focusedDeviceAddress === "") {
      clampCursor()
      return
    }

    var sections = ["connected", "known", "discovered"]
    for (var s = 0; s < sections.length; s++) {
      var section = sections[s]
      if (!sectionVisible(section)) continue
      var list = devicesForSection(section)
      for (var i = 0; i < list.length; i++) {
        if (list[i] && list[i].address === focusedDeviceAddress) {
          focusSection = section
          selectedIndex = i
          clampCursor()
          return
        }
      }
    }

    clampCursor()
  }

  onSelectedIndexChanged: updateFocusedAddress()
  onFocusSectionChanged: updateFocusedAddress()
  onConnectedDevicesChanged: { reselectFocusedDevice(); syncPendingActions() }
  onKnownDevicesChanged: { reselectFocusedDevice(); syncPendingActions() }
  onDiscoveredDevicesChanged: { reselectFocusedDevice(); syncPendingActions() }
  onVisibleSectionsChanged: clampCursor()

  function clampCursor() {
    var sections = visibleSections
    // "header" is virtual and never appears in visibleSections, so it has to
    // be let through: toggling the adapter empties and refills the device
    // lists, and clamping would knock the cursor off the hero switch every
    // time it is used.
    if (focusSection === "header" || focusSection === "tools") return
    if (!sections || !sections.length) {
      selectedIndex = 0
      return
    }
    if (sections.indexOf(focusSection) < 0) {
      focusSection = sections[0]
      selectedIndex = 0
      return
    }
    var count = sectionCount(focusSection)
    if (count === 0) {
      // Section emptied out — bounce to the previous visible one.
      var sIdx = sections.indexOf(focusSection)
      focusSection = sIdx > 0 ? sections[sIdx - 1] : sections[0]
      selectedIndex = Math.max(0, sectionCount(focusSection) - 1)
      return
    }
    if (selectedIndex > count - 1) selectedIndex = count - 1
    if (selectedIndex < 0) selectedIndex = 0
  }

  visible: adapter !== null
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // BlueZ rejects StartDiscovery while the adapter is still powering up, and
  // discovery can also time out on its own. While the panel is open, keep
  // nudging it back on so an enabled adapter is always scanning.
  Timer {
    id: discoveryRetry
    interval: 1000
    repeat: true
    triggeredOnStart: true
    running: root.scanWanted && !root.adapter.discovering
    onTriggered: {
      root.owesDiscoveryStop = true
      root.adapter.discovering = true
    }
  }

  // The way back down. The BlueZ discovery session behind adapter.discovering
  // is held by quickshell's D-Bus connection, so nothing ends it at close:
  // without this timer, one visit to the panel left the radio in inquiry
  // until the next shell restart, starving A2DP audio on the same controller
  // into stutters.
  //
  // A timer bound to the confirmed state rather than a write at close time:
  // quickshell only forwards a discovering write that differs from the last
  // state BlueZ reported, so a stop issued while a just-fired StartDiscovery
  // is still awaiting confirmation would be swallowed and leak the session.
  // Binding to adapter.discovering means a confirmation landing at any point
  // after close re-arms the stop, and a reopen inside the first interval
  // keeps the scan running uninterrupted. Attempts are bounded so a session
  // some other BlueZ client keeps up cannot draw StopDiscovery fire forever.
  Timer {
    id: discoveryStop
    interval: 1000
    repeat: true
    property int attempts: 0
    running: !root.scanWanted && root.owesDiscoveryStop && root.adapter !== null && root.adapter.discovering === true
    onRunningChanged: if (running) attempts = 0
    onTriggered: {
      // The scan now serves the open panel, so the debt moves with it — B may
      // have opened before BlueZ confirmed A's start, in which case B's own
      // open-time adoption saw nothing to adopt.
      var sibling = root.opened ? null : root.openSibling()
      if (sibling) {
        sibling.owesDiscoveryStop = true
        root.owesDiscoveryStop = false
        return
      }
      attempts += 1
      if (attempts > 3) { root.owesDiscoveryStop = false; return }
      root.adapter.discovering = false
    }
  }

  // The debt is settled the moment BlueZ reports discovery down — whether
  // because the stop above landed or the session ended some other way — so a
  // stale claim never touches a scan another client starts later. While the
  // panel is open, discoveryRetry re-incurs it as it restarts the scan.
  Connections {
    target: root.adapter
    function onDiscoveringChanged() {
      if (!root.adapter.discovering) root.owesDiscoveryStop = false
      else root.rescanning = false
    }
  }

  // A destroyed instance cannot wait for BlueZ confirmations, so it hands any
  // debt to a surviving sibling — whose declarative stop catches even a start
  // confirmed after this object is gone — and only writes the stop directly
  // when it is the last one standing.
  Component.onDestruction: {
    if (!owesDiscoveryStop) return
    var items = bar && typeof bar.moduleWidgets === "function" ? bar.moduleWidgets(moduleName) : []
    for (var i = 0; i < items.length; i++) {
      if (items[i] && items[i] !== root) { items[i].owesDiscoveryStop = true; return }
    }
    if (adapter !== null && adapter.discovering) adapter.discovering = false
  }

  // A stop BlueZ never confirms would otherwise leave the button spinning.
  Timer {
    id: rescanTimeout
    interval: 5000
    running: root.rescanning
    onTriggered: root.rescanning = false
  }

  Timer {
    id: pendingTimeout
    // Longer than the helper can take (pair, connect and settle); it reports
    // failures itself, so this only catches one that never came back.
    interval: 50000
    repeat: false
    onTriggered: root.pendingActions = ({})
  }

  Component {
    id: failureTimeout
    Timer {
      id: timeout
      property string address
      property int code
      interval: 5000
      running: true
      onTriggered: {
        // Un reintento puede haber generado otro aviso con el mismo código.
        if (root.failures[address] === timeout) root.setFailure(address, 0)
        timeout.destroy()
      }
    }
  }

  Component {
    id: actionProcess
    Process {
      id: process
      property string action
      property string address
      command: root.deviceCommand(action, address)
      onExited: function(code) {
        root.finishDeviceAction(action, address, code)
        process.destroy()
      }
    }
  }

  Process {
    id: resetProc
    command: ["wh01s17-bluetooth-power", "reset"]
    onExited: function(code) { root.resetFailed = code !== 0 }
  }

  Process {
    id: statusProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var status = Model.parseStatus(text)
        if (status && status.address === root.expandedAddress) root.deviceStatus = status
        else if (status) Qt.callLater(root.refreshDeviceStatus)
      }
    }
  }

  // A phone's keyboard app links and unlinks without BlueZ reporting it here.
  Timer {
    interval: 2000
    repeat: true
    triggeredOnStart: true
    running: root.opened && root.expandedAddress !== ""
    onTriggered: root.refreshDeviceStatus()
  }

  Timer {
    interval: 1000
    repeat: true
    running: root.visibleToOthers && root.opened
    triggeredOnStart: true
    onTriggered: root.now = Date.now()
  }

  // A pairing may still be completing when the visibility runs out.
  Timer {
    interval: 30000
    running: root.watchingPairings && !root.visibleToOthers
    onTriggered: root.watchingPairings = false
  }

  Timer {
    interval: 1000
    repeat: true
    running: root.scanWanted && root.adapter.discovering
    onTriggered: {
      if (root.connectedDevices.length > 0 || Model.heardCount(root.devices) > 0) root.silentSeconds = 0
      else root.silentSeconds += 1
    }
  }

  Timer {
    id: confirmTimeout
    interval: 4000
    onTriggered: root.confirming = ""
  }

  Timer {
    id: audioSwitchTimer
    interval: 500
    repeat: false
    onTriggered: root.switchPendingAudioOutput()
  }

  Timer {
    id: phraseTimer
    interval: 2800
    running: root.opened && root.rotatingPhrases
    repeat: true
    onTriggered: phraseSwap.restart()
  }

  SequentialAnimation {
    id: phraseSwap
    PropertyAnimation {
      target: heroStatus; property: "opacity"
      to: 0.0; duration: 180; easing.type: Easing.OutQuad
    }
    ScriptAction {
      script: root.phraseIndex = (root.phraseIndex + 1) % root.activePhrases.length
    }
    PropertyAnimation {
      target: heroStatus; property: "opacity"
      to: 1.0; duration: 260; easing.type: Easing.InQuad
    }
  }

  Connections {
    target: root
    function onRotatingPhrasesChanged() {
      if (!root.rotatingPhrases) {
        phraseSwap.stop()
        heroStatus.opacity = 1.0
      }
    }
  }

  // Not adapter.enabled: that writes BlueZ's Powered, which nothing persists, so
  // the adapter came back on at the next boot. wh01s17-bluetooth-power moves the
  // rfkill soft block instead, which systemd-rfkill restores across reboots.
  // Powered still follows the block, so the switch and icon read it as before.
  //
  // Asking for a direction rather than a toggle: the helper runs detached and the
  // switch only moves once BlueZ catches up, so a second click inside that window
  // would re-read the old state and undo the first.
  function toggleBluetooth() {
    if (!adapter) return
    Quickshell.execDetached(["wh01s17-bluetooth-power", adapter.enabled ? "off" : "on"])
  }

  IpcHandler {
    target: "core.bluetooth"

    function open() { root.open() }
    function close() { root.close() }
    function show() { root.open() }
    function hide() { root.close() }
    function toggle() { root.toggle() }
    function toggleBluetooth() { root.toggleBluetooth() }
    function toggleVisibility() { root.toggleVisibility() }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.icon
    tooltipText: {
      if (!root.adapter) return "Bluetooth no disponible"
      if (!root.adapter.enabled) return "Bluetooth apagado"
      if (root.visibleToOthers) return "Bluetooth visible como “" + root.adapter.name + "”"
      var connected = root.connectedDevices || []
      if (connected.length === 0) return "Bluetooth encendido · sin dispositivos"
      var names = []
      for (var i = 0; i < connected.length; i++)
        names.push(Model.deviceLabel(connected[i]) || "Dispositivo")
      return "Conectado · " + names.join("\n")
    }
    onPressed: function(b) {
      if (b === Qt.RightButton) root.toggleBluetooth()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onMoveRequested: function(dx, dy) {
        if (!root.cursorActive) { root.cursorActive = true; return }
        if (dy !== 0) root.moveCursor(dy)
        else if (dx !== 0) root.moveCursorH(dx)
      }
      onActivateRequested: if (root.cursorActive) root.activateCursor()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onDeleteRequested: if (root.cursorActive) root.deleteSelected()
      onTextKey: function(t) {
        if (t === "b" || t === "B") root.toggleBluetooth()
        else if (t === "r" || t === "R") root.rescan()
        else if (t === "v" || t === "V") root.toggleVisibility()
        else if (root.newDeviceAddress !== "" && (t === "t" || t === "T")) root.answerNewDevice(true)
        else if (root.newDeviceAddress !== "" && (t === "n" || t === "N")) root.answerNewDevice(false)
      }

      Column {
        id: column
        anchors.fill: parent
        spacing: Style.space(14)

        // ---------- Hero: Bluetooth icon · status ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, heroActions.implicitHeight)

          // Status only — the switch owns toggling, mouse and keyboard alike.
          Text {
            id: heroIcon
            textFormat: Text.PlainText
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            text: root.icon
            color: root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.display
            opacity: root.adapter && root.adapter.enabled ? 1.0 : 0.5
          }

          // Rescan and the compact on/off switch on the trailing edge of the hero.
          Row {
            id: heroActions
            spacing: Style.space(8)
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter

            Button {
              id: rescanAction
              visible: root.canRescan
              iconText: "󰑐"
              iconSpinning: root.rescanning
              tooltipText: root.rescanning ? "Scanning…" : "Rescan devices"
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              iconSize: Style.font.subtitle * 1.5
              horizontalPadding: Style.space(5)
              verticalPadding: Style.space(2)
              hasCursor: root.rescanHeaderHasCursor
              anchors.verticalCenter: parent.verticalCenter
              onHovered: function(on) { if (on) root.setHeaderCursor(root.rescanHeaderIndex) }
              onClicked: root.rescan()
            }

            ToggleSwitch {
              id: powerSwitch
              visible: !!root.adapter
              checked: !!root.adapter && root.adapter.enabled
              hasCursor: root.headerHasCursor
              foreground: root.bar.foreground
              anchors.verticalCenter: parent.verticalCenter
              onHovered: function(on) { if (on) root.setHeaderCursor(root.toggleHeaderIndex) }
              onToggled: root.toggleBluetooth()

              PanelToolTip {
                visible: powerSwitch.containsMouse
                text: root.toggleHint
                fontFamily: root.bar.fontFamily
              }
            }
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(14)
            anchors.right: parent.right
            anchors.rightMargin: heroActions.width > 0 ? heroActions.width + Style.space(12) : 0
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              text: "Bluetooth"
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
              width: parent.width
            }

            Text {
              id: heroStatus
              textFormat: Text.PlainText
              text: root.heroStatusText.toUpperCase()
              color: Qt.darker(root.bar.foreground, 1.4)
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1.2
              elide: Text.ElideRight
              width: parent.width
            }
          }
        }

        // ---------- Tools: visibility · adapter reset ----------
        Row {
          id: tools
          visible: root.toolsAvailable
          width: parent.width
          spacing: Style.space(8)
          readonly property real cellWidth: (width - spacing) / 2

          Button {
            width: tools.cellWidth
            bordered: true
            selected: root.visibleToOthers
            iconText: root.visibleToOthers ? "" : "󰈉"
            text: root.visibleToOthers ? "Visible" : "Make visible"
            tooltipText: root.visibleToOthers ? "Hide this computer (v)" : "Let phones and other computers find this one (v)"
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.bodySmall
            hasCursor: root.cursorActive && root.focusSection === "tools" && root.toolIndex === 0
            onHovered: function(on) { if (on) root.setToolCursor(0) }
            onClicked: root.toggleVisibility()
          }

          Button {
            width: tools.cellWidth
            bordered: true
            iconText: "󰜉"
            text: root.confirming === "reset" ? "Click to confirm" : "Restart adapter"
            tooltipText: "Turns the radio off and on. Use it when nothing connects"
            foreground: root.confirming === "reset" ? root.bar.urgent : root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.bodySmall
            hasCursor: root.cursorActive && root.focusSection === "tools" && root.toolIndex === 1
            onHovered: function(on) { if (on) root.setToolCursor(1) }
            onClicked: root.resetAdapter()
          }
        }

        CursorSurface {
          id: noticeBox
          visible: root.notice !== null
          width: parent.width
          bordered: true
          foreground: root.bar.foreground
          implicitHeight: noticeColumn.implicitHeight + Style.space(20)
          readonly property string kind: root.notice ? root.notice.kind : ""

          Column {
            id: noticeColumn
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.margins: Style.space(10)
            spacing: Style.space(8)

            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: root.notice ? root.notice.text : ""
              color: noticeBox.kind === "stuck" || noticeBox.kind === "new" ? root.bar.urgent : root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.WordWrap
            }

            Row {
              visible: noticeBox.kind === "new" || noticeBox.kind === "repair"
              spacing: Style.space(8)

              Button {
                visible: noticeBox.kind === "new"
                bordered: true
                text: "Trust it (t)"
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.bodySmall
                onClicked: root.answerNewDevice(true)
              }

              Button {
                bordered: true
                text: noticeBox.kind === "new" ? "Remove it (n)" : "Cancel"
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.bodySmall
                onClicked: noticeBox.kind === "new" ? root.answerNewDevice(false) : root.cancelRepair()
              }
            }
          }
        }

        // Scrollable device list — capped so a noisy neighborhood doesn't
        // grow the popup past the screen.
        PanelSeparator {
          foreground: root.bar.foreground
        }

        Column {
          id: connectedList
          visible: root.connectedDevices.length > 0
          width: parent.width
          spacing: Style.space(10)

          PanelSectionHeader {
            text: "CONNECTED"
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }

          Repeater {
            model: root.connectedRows
            DeviceRow {
              required property var modelData
              required property int index
              width: connectedList.width
              dev: modelData
              rowIndex: index
              sectionName: "connected"
              isDiscovered: false
            }
          }
        }

        PanelSeparator {
          visible: root.connectedDevices.length > 0 && root.scrollRows.length > 0
          foreground: root.bar.foreground
        }

        // ListView, not a Flickable: it owns the scroll position, so it keeps
        // the current row visible on j/k, re-clamps itself when discovery
        // shortens the list, and — because Contain only moves when a row is
        // actually clipped — never lurches under a hovering mouse.
        ListView {
          id: deviceListView
          width: parent.width
          height: Math.min(contentHeight, Style.space(400))
          spacing: Style.space(10)
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          interactive: contentHeight > height

          ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

          model: root.scrollRows
          currentIndex: root.scrollRowIndex
          // Deferred by a turn. Called straight out of the signal the position
          // does not take — verified with the cursor six rows down and
          // contentY still 0 — because scrollRows is rebuilt every time
          // discovery reports, and swapping the model resets the view out from
          // under the call. Network's list is stable enough not to need this.
          onCurrentIndexChanged: if (currentIndex >= 0) Qt.callLater(keepCurrentVisible)
          function keepCurrentVisible() {
            if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Contain)
          }

          delegate: Item {
            required property var modelData
            required property int index
            readonly property string sectionTitle: root.scrollSectionTitle(index)

            width: ListView.view.width
            height: delegateColumn.implicitHeight

            Column {
              id: delegateColumn
              width: parent.width
              spacing: Style.space(10)

              PanelSeparator {
                visible: index > 0 && sectionTitle !== ""
                height: visible ? implicitHeight : 0
                foreground: root.bar.foreground
              }

              PanelSectionHeader {
                visible: sectionTitle !== ""
                height: visible ? implicitHeight : 0
                text: sectionTitle
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
              }

              DeviceRow {
                width: parent.width
                dev: modelData.dev
                rowIndex: modelData.indexInSection
                sectionName: modelData.section
                isDiscovered: modelData.section === "discovered"
              }
            }
          }
        }

        Text {
          textFormat: Text.PlainText
          visible: root.connectedDevices.length === 0 && root.scrollRows.length === 0 && !root.visibleToOthers && !root.resetting
          text: !root.adapter ? "No Bluetooth adapter"
              : !root.adapter.enabled ? "Turn Bluetooth on to scan"
              : "Scanning for devices…"
          color: Qt.darker(root.bar.foreground, 1.5)
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.bodySmall
          wrapMode: Text.WordWrap
          width: parent.width
        }
      }
    }
  }

  // Two-line device row showing name + live status. Pending state is owned
  // by the panel so it survives rows moving between sections.
  component DeviceRow: CursorSurface {
    id: row
    required property var dev
    required property int rowIndex
    required property string sectionName
    required property bool isDiscovered

    readonly property bool isConnected: dev && dev.connected
    readonly property int devState: dev && dev.state !== undefined ? dev.state : -1
    readonly property string action: root.pendingAction(dev ? dev.address : "")
    readonly property string actionTooltip: {
      if (!dev) return ""
      if (isConnected) return "Disconnect"
      if (isDiscovered) return "Pair"
      return "Connect"
    }

    readonly property bool rowSelected: root.cursorActive && root.focusSection === sectionName && root.selectedIndex === rowIndex
    readonly property bool forgetAvailable: (sectionName === "known" || sectionName === "connected") && !isDiscovered
    readonly property bool showForgetButton: forgetAvailable && (rowMouse.containsMouse || rowSelected)
    readonly property bool expanded: forgetAvailable && dev.address === root.expandedAddress
    readonly property int failure: root.failures[dev ? dev.address : ""]?.code || 0

    function focusAction(index) {
      root.cursorActive = true
      root.focusSection = sectionName
      root.selectedIndex = rowIndex
      root.rowAction = index
    }

    hasCursor: rowSelected && !root.actionFocused
    current: isConnected
    foreground: root.bar.foreground
    fill: root.hoverFill
    currentFill: root.selectedFill

    readonly property string statusText: {
      if (!dev) return ""
      if (action === "forgetting") return "Forgetting…"
      if (action === "disconnecting" || devState === 2) return "Disconnecting…"
      if (isConnected) {
        if (dev.batteryAvailable) return Math.round(dev.battery * 100) + "%"
        return sectionName === "connected" ? "" : "Connected"
      }
      if (action === "connecting" || devState === 3 || dev.pairing === true) return "Connecting…"
      if (failure !== 0) return Model.failureText(failure)
      return ""
    }

    readonly property color statusColor: {
      if (isConnected) return root.bar.foreground
      if (action !== "" || devState === 3 || dev.pairing === true) return root.bar.foreground
      return failure !== 0 ? root.bar.urgent : Qt.darker(root.bar.foreground, 1.5)
    }

    readonly property real headHeight: rowContent.implicitHeight + Style.spacing.rowPaddingX
    implicitHeight: headHeight + (expanded ? details.implicitHeight + Style.space(10) : 0)

    MouseArea {
      id: rowMouse
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      height: row.headHeight
      hoverEnabled: true
      acceptedButtons: Qt.LeftButton | Qt.RightButton
      cursorShape: row.dev ? Qt.PointingHandCursor : Qt.ArrowCursor

      onContainsMouseChanged: if (containsMouse) {
        root.cursorActive = true
        root.focusSection = row.sectionName
        root.selectedIndex = row.rowIndex
        root.rowAction = -1
      }

      onClicked: function(mouse) {
        var dev = root.deviceFor(row)
        if (!dev) return
        if (mouse.button === Qt.RightButton) {
          if (row.isConnected) root.disconnectDevice(dev)
          else if (!row.isDiscovered) root.forgetDevice(dev)
          return
        }
        if (row.isConnected) root.disconnectDevice(dev)
        else root.connectDevice(dev)
      }
    }

    PanelToolTip {
      visible: row.actionTooltip !== "" && rowMouse.containsMouse && !root.actionFocused
      text: row.actionTooltip
      fontFamily: root.bar.fontFamily
    }

    Item {
      id: rowContent
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.topMargin: Style.spacing.rowPaddingX / 2
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      height: implicitHeight
      implicitHeight: Math.max(deviceIcon.implicitHeight, info.implicitHeight, forgetBtn.implicitHeight)

      Text {
        id: deviceIcon
        textFormat: Text.PlainText
        text: row.isConnected ? "󰂱" : "󰂯"
        color: row.statusColor
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.heading
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
      }

      Column {
        id: info
        spacing: Style.space(1)
        anchors.left: deviceIcon.right
        anchors.leftMargin: Style.space(10)
        anchors.right: detailsBtn.visible ? detailsBtn.left : parent.right
        anchors.rightMargin: detailsBtn.visible ? Style.space(8) : 0
        anchors.verticalCenter: parent.verticalCenter

        Text {
          textFormat: Text.PlainText
          text: root.deviceLabel(row.dev) || "Device"
          color: root.bar.foreground
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.body
          elide: Text.ElideRight
          width: parent.width
        }
        Text {
          textFormat: Text.PlainText
          visible: row.statusText !== ""
          text: row.statusText
          color: row.statusColor
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
          width: parent.width
        }
      }

      PanelActionButton {
        id: detailsBtn
        anchors.right: forgetBtn.left
        anchors.rightMargin: Style.space(4)
        anchors.verticalCenter: parent.verticalCenter
        visible: row.forgetAvailable
        iconText: row.expanded ? "󰅀" : "󰅂"
        tooltipText: row.expanded ? "Hide details" : "Details"
        foreground: root.bar.foreground
        fontFamily: root.bar.fontFamily
        hasCursor: row.rowSelected && root.rowAction === 0
        onHovered: function(on) { row.actionHovered(0, on) }
        onClicked: root.runRowAction(root.deviceFor(row), 0)
      }

      PanelActionButton {
        id: forgetBtn
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        // Opacity, so the details button keeps its place when this one shows.
        opacity: row.showForgetButton ? 1 : 0
        visible: row.forgetAvailable
        iconText: "󰅙"
        tooltipText: "Forget"
        foreground: root.bar.foreground
        hoverColor: root.bar.foreground
        fontFamily: root.bar.fontFamily
        hasCursor: row.rowSelected && root.rowAction === 1
        onHovered: function(on) { row.actionHovered(1, on) }
        onClicked: root.runRowAction(root.deviceFor(row), 1)
      }
    }

    function actionHovered(index, on) {
      if (on) focusAction(index)
      else if (rowMouse.containsMouse) root.rowAction = -1
    }

    Column {
      id: details
      visible: row.expanded
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: rowContent.bottom
      anchors.topMargin: Style.space(8)
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(8)

      Text {
        textFormat: Text.PlainText
        width: parent.width
        text: {
          if (!row.expanded) return ""
          var input = Model.inputText(row.dev, root.deviceStatus)
          return Model.kindLabel(row.dev.icon) + " · " + row.dev.address + (input !== "" ? "\n" + input : "")
        }
        color: Qt.darker(root.bar.foreground, 1.3)
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
      }

      Row {
        id: detailActions
        width: parent.width
        spacing: Style.space(8)
        readonly property real cellWidth: (width - spacing) / 2

        Button {
          width: detailActions.cellWidth
          bordered: true
          selected: row.dev ? row.dev.trusted : false
          text: row.dev && row.dev.trusted ? "Trusted" : "Not trusted"
          tooltipText: "Trusted devices reconnect on their own"
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          fontSize: Style.font.bodySmall
          hasCursor: row.rowSelected && root.rowAction === 2
          onHovered: function(on) { if (on) row.focusAction(2) }
          onClicked: root.runRowAction(root.deviceFor(row), 2)
        }

        Button {
          width: detailActions.cellWidth
          bordered: true
          readonly property bool asking: !!row.dev && root.confirming === row.dev.address
          text: asking ? "Click to confirm" : "Pair again"
          tooltipText: "Forgets the device and guides you through a new pairing"
          foreground: asking ? root.bar.urgent : root.bar.foreground
          fontFamily: root.bar.fontFamily
          fontSize: Style.font.bodySmall
          hasCursor: row.rowSelected && root.rowAction === 3
          onHovered: function(on) { if (on) row.focusAction(3) }
          onClicked: root.runRowAction(root.deviceFor(row), 3)
        }
      }
    }
  }
}
