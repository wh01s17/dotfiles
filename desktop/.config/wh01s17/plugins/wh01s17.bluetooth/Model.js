function deviceLabel(device) {
  if (!device) return ""
  return String(device.deviceName || device.name || "").trim()
}

function toArray(values) {
  if (!values) return []
  if (Array.isArray(values)) return values.slice()

  var length = Number(values.length || 0)
  if (!isFinite(length) || length <= 0) return []

  var list = []
  for (var i = 0; i < length; i++) list.push(values[i])
  return list
}

function isUuidLike(value) {
  var text = String(value || "").trim()
  if (text === "") return false
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(text)
    || /^[0-9a-f]{32}$/i.test(text)
    || /^0x[0-9a-f]{4,32}$/i.test(text)
    || /^0000[0-9a-f]{4}-0000-1000-8000-00805f9b34fb$/i.test(text)
}

function isAddressLike(value) {
  var text = String(value || "").trim()
  return /^([0-9a-f]{2}[:-]){5}[0-9a-f]{2}$/i.test(text)
}

function normalizedAddress(value) {
  return String(value || "").trim().toLowerCase().replace(/[^0-9a-f]/g, "")
}

function hasHumanName(device) {
  var label = deviceLabel(device)
  return label !== "" && !isUuidLike(label) && !isAddressLike(label)
}

function nodeProps(node) {
  return node && node.ready && node.properties ? node.properties : {}
}

function nodeText(node) {
  var props = nodeProps(node)
  return [
    node ? node.name : "",
    node ? node.description : "",
    node ? node.nickname : "",
    node ? node.nick : "",
    props["node.name"],
    props["node.description"],
    props["node.nick"],
    props["device.name"],
    props["device.description"],
    props["device.product.name"],
    props["device.alias"],
    props["device.string"],
    props["api.bluez5.address"],
    props["bluez5.address"],
    props["media.name"]
  ].join(" ").toLowerCase()
}

function bluetoothSinkMatchesDevice(node, device) {
  if (!node || !node.isSink || node.isStream || !device) return false

  var address = normalizedAddress(device.address)
  var text = nodeText(node)
  if (address !== "" && normalizedAddress(text).indexOf(address) !== -1) return true

  var label = deviceLabel(device).toLowerCase()
  return label !== "" && text.indexOf(label) !== -1
}

function sortedByLabel(devices) {
  var list = toArray(devices)
  list.sort(function(a, b) { return deviceLabel(a).localeCompare(deviceLabel(b)) })
  return list
}

// Primitives-only projection of a BlueZ device for list-model rows. Holding
// the Device QObject in model data puts a live wrapper into every delegate's
// var property, and BlueZ churn (discovery timeouts, unpair) can destroy the
// object while a delegate is still incubating, which segfaults quickshell.
// Actions resolve the backend object via Panel.deviceFor().
function deviceRow(d) {
  if (!d) return null
  return {
    address: d.address || "",
    name: d.name || "",
    deviceName: d.deviceName || "",
    connected: !!d.connected,
    state: d.state !== undefined ? d.state : -1,
    batteryAvailable: !!d.batteryAvailable,
    battery: d.battery !== undefined ? d.battery : 0,
    pairing: !!d.pairing,
    trusted: !!d.trusted,
    icon: d.icon || ""
  }
}

// Exit codes of bin/wh01s17-bluetooth-device.
function failureText(code) {
  if (code === 10) return "No answer. Is it on and nearby?"
  if (code === 11) return "Pairing key rejected. Pair it again"
  if (code === 12) return "Busy. Try again in a few seconds"
  if (code === 13) return "Nothing to connect to on the device"
  if (code === 14) return "The device closed the connection"
  if (code === 124) return "Timed out"
  return "Could not connect"
}

function kindLabel(icon) {
  var name = String(icon || "")
  if (name === "phone") return "Phone"
  if (name === "computer") return "Computer"
  if (name === "input-keyboard") return "Keyboard"
  if (name === "input-mouse") return "Mouse"
  if (name === "input-tablet") return "Tablet"
  if (name === "input-gaming") return "Gamepad"
  if (name.indexOf("audio") === 0) return "Audio"
  return "Device"
}

// Phones and computers look for this machine, so it has to be visible to them.
// Everything else waits in pairing mode for this machine to find it.
function pairsFromDevice(icon) {
  return icon === "phone" || icon === "computer"
}

function pairedAddresses(devices) {
  var list = toArray(devices)
  var addresses = []
  for (var i = 0; i < list.length; i++) {
    var d = list[i]
    if (d && d.address && (d.paired || d.bonded)) addresses.push(d.address)
  }
  return addresses.sort()
}

function difference(list, other) {
  return list.filter(function(item) { return other.indexOf(item) < 0 })
}

function intersection(list, other) {
  return list.filter(function(item) { return other.indexOf(item) >= 0 })
}

// Devices the scan itself turned up: BlueZ lists paired ones whether or not
// the adapter hears them.
function heardCount(devices) {
  return toArray(devices).filter(function(d) {
    return d && !d.paired && !d.bonded && !d.trusted
  }).length
}

function hasAction(actions, action) {
  for (var address in actions || {}) if (actions[address] === action) return true
  return false
}

function remainingText(milliseconds) {
  var seconds = Math.max(0, Math.ceil(milliseconds / 1000))
  var rest = seconds % 60
  return Math.floor(seconds / 60) + ":" + (rest < 10 ? "0" : "") + rest
}

function parseStatus(text) {
  try {
    var status = JSON.parse(text)
    return status && status.address ? status : null
  } catch (e) {
    return null
  }
}

// What the details say about a device used as a keyboard or mouse. Phone apps
// publish that service only while they run, and BlueZ keeps the services it
// read when pairing, so a phone paired without the app open has to be paired
// again.
function inputText(row, status) {
  if (!row || !status || status.address !== row.address) return ""
  var phone = pairsFromDevice(row.icon)
  if (status.inputActive) return "Keyboard/mouse: working"
  if (!status.input) return phone ? "Keyboard/mouse: not offered. Open the keyboard app on it and pair again" : ""
  if (!row.connected) return "Keyboard/mouse: not connected"
  return phone
    ? "Keyboard/mouse: not linked. Connect from its keyboard app; if that fails, pair again with the app open"
    : "Keyboard/mouse: not linked"
}

function deviceLists(devices) {
  var values = toArray(devices)
  var connected = []
  var known = []
  var discovered = []

  for (var i = 0; i < values.length; i++) {
    var d = values[i]
    if (!d || !hasHumanName(d)) continue
    if (d.connected) connected.push(d)
    else if (d.paired || d.bonded || d.trusted) known.push(d)
    else discovered.push(d)
  }

  return {
    connected: sortedByLabel(connected),
    known: sortedByLabel(known),
    discovered: sortedByLabel(discovered)
  }
}

function cloneMap(map) {
  var next = ({})
  for (var key in map || {}) next[key] = map[key]
  return next
}

function pendingAction(actions, address) {
  return address && actions && actions[address] ? actions[address] : ""
}

function withPendingAction(actions, address, action) {
  var next = cloneMap(actions)
  if (!address) return next
  if (action) next[address] = action
  else delete next[address]
  return next
}

function visibleSections(lists, discovering) {
  var sections = []
  if (lists && lists.connected && lists.connected.length > 0) sections.push("connected")
  if (lists && lists.known && lists.known.length > 0) sections.push("known")
  if (discovering && lists && lists.discovered && lists.discovered.length > 0) sections.push("discovered")
  return sections
}

function sectionDevices(lists, section) {
  if (!lists) return []
  if (section === "connected") return lists.connected || []
  if (section === "known") return lists.known || []
  if (section === "discovered") return lists.discovered || []
  return []
}

if (typeof module !== "undefined") {
  module.exports = {
    deviceLabel: deviceLabel,
    toArray: toArray,
    isUuidLike: isUuidLike,
    isAddressLike: isAddressLike,
    normalizedAddress: normalizedAddress,
    hasHumanName: hasHumanName,
    nodeProps: nodeProps,
    nodeText: nodeText,
    bluetoothSinkMatchesDevice: bluetoothSinkMatchesDevice,
    sortedByLabel: sortedByLabel,
    deviceRow: deviceRow,
    failureText: failureText,
    kindLabel: kindLabel,
    pairsFromDevice: pairsFromDevice,
    pairedAddresses: pairedAddresses,
    difference: difference,
    intersection: intersection,
    heardCount: heardCount,
    hasAction: hasAction,
    remainingText: remainingText,
    parseStatus: parseStatus,
    inputText: inputText,
    deviceLists: deviceLists,
    cloneMap: cloneMap,
    pendingAction: pendingAction,
    withPendingAction: withPendingAction,
    visibleSections: visibleSections,
    sectionDevices: sectionDevices
  }
}
