"""Check E: a repo recreated under a deleted repo's name gets a new ID, so it cannot publish that project's images."""
import sys
from app import ORG, call, create_repo, token
from check_e import CALLER, SHARED, seed, watch

name = "spike-b"
print("deleted:", call("DELETE", f"/repos/{ORG}/{name}", token(name))[0])
status, reply = create_repo(token(), name)
assert status == 201, (status, reply)
print("new id:", reply["id"])
tok = token()
good = CALLER % (SHARED, sys.argv[1])
commits = seed(tok, name, {"main": good, "changes/0001": good})
failed = watch(tok, {(name, commits["main"]): ("REFUSED: the recreated repo publishes releases", {"signin"}),
                     (name, commits["changes/0001"]): ("REFUSED: the recreated repo publishes previews", {"signin"})})
sys.exit(bool(failed))
