import Foundation
import PistachioCore

// The broker without a window, for development and for Macs where the app is not installed yet.
// The app runs the same Broker; run one or the other, not both.

let env = ProcessInfo.processInfo.environment
let store = KeychainStore.automatic(accessGroup: Setting.value("ACCESS_GROUP", in: env))
try? Paths.adoptLegacySupportDir()
_ = StoreMigration.rename(in: store)
let broker = Broker(store: store, approver: SystemApprover(), allowsPush: false)

FileHandle.standardError.write(Data("""
pistachio-broker
  storage:  \(store.location)
  approval: \(broker.approver.method)
  socket:   \(Paths.socket)

""".utf8))

do {
    try broker.serve()
} catch {
    FileHandle.standardError.write(Data("pistachio-broker: \(error)\n".utf8))
    exit(1)
}
