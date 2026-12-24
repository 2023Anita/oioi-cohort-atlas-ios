#!/usr/bin/env python3
"""b31: XcodeGen sets a StoreKit configuration only on a scheme's Run action. SKTestSession in hosted tests needs it on
the Test action too (without it the simulator's StoreKit test daemon refuses the session: SKInternalErrorDomain 3,
"Error saving configuration file", no products). Run after `xcodegen generate`:
  python3 tools/ci_storekit_scheme.py [CohortAtlas.xcodeproj] [scheme] [path relative to the project root]"""
import os, re, sys

proj = sys.argv[1] if len(sys.argv) > 1 else "CohortAtlas.xcodeproj"
scheme = sys.argv[2] if len(sys.argv) > 2 else "CohortAtlas"
conf = sys.argv[3] if len(sys.argv) > 3 else "StoreKit/Products.storekit"
path = os.path.join(proj, "xcshareddata", "xcschemes", scheme + ".xcscheme")
s = open(path, encoding="utf-8").read()
ref = f'      <StoreKitConfigurationFileReference\n         identifier = "../../{conf}">\n      </StoreKitConfigurationFileReference>\n'
test = re.search(r"<TestAction\b.*?</TestAction>", s, re.S)
if not test:
    sys.exit(f"no TestAction in {path}")
if "StoreKitConfigurationFileReference" in test.group(0):
    print("TestAction already has a StoreKit configuration")
else:
    block = test.group(0).replace("</TestAction>", ref + "   </TestAction>")
    s = s[:test.start()] + block + s[test.end():]
    open(path, "w", encoding="utf-8").write(s)
    print(f"{path}: TestAction StoreKit configuration → ../../{conf}")
print("Run action:", "yes" if re.search(r"<LaunchAction\b.*?StoreKitConfigurationFileReference.*?</LaunchAction>", s, re.S) else "no")
