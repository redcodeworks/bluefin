"""Add a sigstoreSigned rule for one repository to a containers policy.json (same shape octarine-os uses).

usage: add-policy-rule.py IN OUT KEY_PATH_ON_TARGET REPOSITORY
The rule goes before the catch-all "" scope, so it wins; the rest of the policy is unchanged.
"""
import json
import sys

src, dst, key, repo = sys.argv[1:5]
policy = json.load(open(src))
scopes = policy["transports"]["docker"]
catch_all = scopes.pop("", None)
scopes[repo] = [{"type": "sigstoreSigned", "keyPath": key, "signedIdentity": {"type": "matchRepository"}}]
if catch_all is not None:
    scopes[""] = catch_all
with open(dst, "w") as f:
    json.dump(policy, f, indent=4)
    f.write("\n")
