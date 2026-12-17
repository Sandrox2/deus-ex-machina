import Foundation
for path in ["http://127.0.0.1:8770", "http://127.0.0.1:8770/", "http://127.0.0.1:8770/index.html"] {
    precondition(Connection.trusted(URL(string: path)))
}
for path in ["https://127.0.0.1:8770/", "http://localhost:8770/", "http://127.0.0.1:8771/",
             "http://127.0.0.1:8770/other", "http://127.0.0.1:8770/?redirect=1", "http://127.0.0.1:8770@outside.test/"] {
    precondition(!Connection.trusted(URL(string: path)))
}
var c = Connection()
precondition(!c.canStart)
precondition(!c.update(server: true, ears: true, pid: 12))
c.pageReady = true
precondition(!c.canStart)
c.wantsMic = true
precondition(c.canStart)
precondition(!c.update(server: false, ears: true, pid: nil))
precondition(!c.canStart)
precondition(!c.update(server: true, ears: true, pid: 12))
precondition(!c.canStart)
c.pageReady = true
precondition(c.canStart)
precondition(c.update(server: true, ears: true, pid: 13))
c.pageReady = true
precondition(!c.wantsMic && !c.canStart)
print("OK: trusted navigation, reconnection, different session")
