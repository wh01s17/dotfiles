// The Bluetooth panel's model (plugins/wh01s17.bluetooth/Model.js).
const assert = require("assert")
const fs = require("fs")
const path = require("path")
const m = require("../desktop/.config/wh01s17/plugins/wh01s17.bluetooth/Model.js")

const phone = { address: "AA:AA:AA:AA:AA:AA", name: "Phone", icon: "phone", paired: true, bonded: true, trusted: true }
const speaker = { address: "BB:BB:BB:BB:BB:BB", name: "Speaker", icon: "audio-card", paired: true }
const stranger = { address: "CC:CC:CC:CC:CC:CC", name: "" }

// Every reason the helper exits with has its own message.
const helper = fs.readFileSync(path.join(__dirname, "../platform/.local/share/wh01s17/bin/wh01s17-bluetooth-device"), "utf8")
const codes = [...new Set([...helper.matchAll(/echo (\d+)/g)].map(match => Number(match[1])))].filter(code => code !== 1)
assert.deepStrictEqual(codes.sort((a, b) => a - b), [10, 11, 12, 13, 14, 124])
for (const code of codes) assert.notStrictEqual(m.failureText(code), m.failureText(1), `code ${code}`)

// A device forgotten and paired again counts as new.
const before = m.pairedAddresses([speaker, phone, stranger])
assert.deepStrictEqual(before, [phone.address, speaker.address])
const forgotten = m.intersection(before, m.pairedAddresses([speaker]))
assert.deepStrictEqual(m.difference(before, forgotten), [phone.address])

// Paired devices say nothing about whether the adapter still hears anything.
assert.strictEqual(m.heardCount([phone, speaker]), 0)
assert.strictEqual(m.heardCount([phone, speaker, stranger]), 1)

assert.strictEqual(m.remainingText(180000), "3:00")
assert.strictEqual(m.remainingText(61001), "1:02")
assert.strictEqual(m.remainingText(-5), "0:00")

assert(m.hasAction({ a: "connecting" }, "connecting"))
assert(!m.hasAction({ a: "forgetting" }, "connecting"))

assert(m.pairsFromDevice("phone") && !m.pairsFromDevice("audio-card"))

const row = connected => m.deviceRow({ ...phone, connected })
const status = (input, inputActive) => m.parseStatus(JSON.stringify({ address: phone.address, input, inputActive }))
assert.match(m.inputText(row(true), status(true, true)), /working/)
assert.match(m.inputText(row(true), status(true, false)), /not linked/)
assert.match(m.inputText(row(false), status(true, false)), /not connected/)
assert.match(m.inputText(row(true), status(false, false)), /not offered/)
assert.strictEqual(m.inputText(m.deviceRow(speaker), status(true, true)), "") // another device's status
assert.strictEqual(m.inputText(m.deviceRow(speaker), m.parseStatus(`{"address":"${speaker.address}"}`)), "")
assert.strictEqual(m.parseStatus("not json"), null)
