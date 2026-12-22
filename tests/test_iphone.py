from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
ONE, TWO, THREE = (n * 8 + "-aaaa-4bbb-8ccc-0123456789ab" for n in "123")
SECOND = ',{"hardwareProperties":{"udid":"OTHER","productType":"iPhone12,1"},"connectionProperties":{"transportType":"wired"}}'
# Xcode, the phone and the Mac's settings, as far as scripts/release-iphone.sh asks them anything. The phone is a file.
FAKE = r"""#!/bin/bash
echo "$(basename "$0") $*" >> "$HOME/asked"
last="${!#}"; app=build/iphone/Build/Products/Release-iphoneos/Voce.app
while [[ "$1" == devicectl ]]; do shift; done
for word in "$@"; do if [[ "${before:-}" == --json-output ]]; then json="$word"; fi; before="$word"; done
case "$(basename "$0") $1 $2 $3" in
  "xcodebuild -version "*) ;;
  xcodebuild*) if [[ -n "${FAILS:-}" ]]; then echo "$FAILS"; exit 65; fi
    sleep "${SLOW:-0}"; mkdir -p $app; echo "$PERMIT" > $app/embedded.mobileprovision ;;
  ioreg*) echo "${SCREEN:-}" ;;
  security\ cms*) cat "$last" ;;
  plutil\ *UUID*) cat ;;
  plutil\ *ExpirationDate*) echo 2027-01-07T12:00:00Z ;;
  codesign*) for word in "$@"; do if [[ "$word" == *certificates=* ]]; then echo "${CERTIFICATE:-one}" > "${word#*=}0"; fi; done ;;
  defaults\ read*) cat "$HOME/$3" ;;
  defaults\ write*) echo "$last" > "$HOME/$3" ;;
  xcrun\ list*) echo '{"result":{"devices":[{"hardwareProperties":{"udid":"PHONE","productType":"iPhone17,1"},
    "connectionProperties":{"transportType":"'"${NEAR-localNetwork}"'"}}'"${MORE:-}"']}}' > "$json" ;;
  *profile\ list) tr a-f A-F < "$HOME/phone" > "$json" ;;
  *profile\ install) if [[ -z "${LOST:-}" ]]; then cat "$last" >> "$HOME/phone"; fi ;;
  *profile\ remove) grep -vi "$last" "$HOME/phone" > "$HOME/rest"; mv "$HOME/rest" "$HOME/phone" ;;
  *install\ app) cat "$last/embedded.mobileprovision" >> "$HOME/phone" ;;
esac
"""


class AppOnThePhone(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        for folder in ("bin", "scripts"):
            (self.home / folder).mkdir()
        shutil.copy(ROOT / "scripts/release-iphone.sh", self.home / "scripts")
        (self.home / "fake").write_text(FAKE)
        (self.home / "fake").chmod(0o755)
        for name in ("xcodebuild", "ioreg", "security", "plutil", "codesign", "defaults", "xcrun"):
            (self.home / "bin" / name).symlink_to(self.home / "fake")

    def start(self, *words, **given):
        env = {"HOME": str(self.home), "PATH": f"{self.home}/bin:/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": tempfile.gettempdir(), **given}
        return subprocess.Popen(["/bin/bash", self.home / "scripts/release-iphone.sh", *words], env=env, text=True,
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

    def run_script(self, *words, **given):
        (self.home / "asked").write_text("")
        work = self.start(*words, **given)
        self.said = work.communicate(timeout=30)[0]
        self.asked = (self.home / "asked").read_text()
        return work.returncode

    def put(self, permit=ONE, **given):
        self.assertEqual(self.run_script(TEAM="ABCDE12345", BUNDLE="com.example.app", PERMIT=permit, **given), 0, self.said)

    @property
    def phone(self):
        return (self.home / "phone").read_text().split()

    def test_renews_what_was_put_there(self):
        self.assertEqual(self.run_script("renew", PERMIT=ONE), 1)
        self.assertIn("Nothing to renew yet", self.said)
        self.put()
        self.assertEqual(self.run_script("renew", PERMIT=TWO, MORE=SECOND), 0, self.said)
        self.assertEqual(self.phone, [TWO])
        self.assertIn("PRODUCT_BUNDLE_IDENTIFIER=com.example.app", self.asked)
        self.assertNotIn("OTHER", self.asked)
        self.assertNotIn("install app", self.asked)

    def test_never_without_a_permit(self):
        self.put()
        self.assertEqual(self.run_script("renew", PERMIT=TWO, LOST="1"), 1)         # it did not get there: the old one stays
        self.assertEqual(self.phone, [ONE])
        self.assertEqual(self.run_script("renew", PERMIT=ONE), 0, self.said)          # Apple gave the same one again
        self.assertIn(ONE, self.phone)
        self.assertEqual(self.run_script("renew", PERMIT=""), 1)
        self.assertEqual(self.run_script("renew", PERMIT=THREE, CERTIFICATE="two"), 0, self.said)
        self.assertIn("install app", self.asked)                                        # signed by another: the app goes as well
        self.assertIn(THREE, self.phone)

    def test_says_what_is_in_the_way(self):
        self.put()
        locked = '"CGSSessionScreenIsLocked"=Yes'
        for given, code in (({"NEAR": ""}, 3), ({"SCREEN": locked}, 4), ({"FAILS": "error: No Accounts"}, 5), ({"FAILS": "error"}, 1)):
            self.assertEqual(self.run_script("renew", PERMIT=TWO, **given), code, self.said)
            self.assertEqual("PRODUCT_BUNDLE" in self.asked, code in (1, 5))        # Xcode is not even asked
        self.assertEqual(self.phone, [ONE])

    def test_one_at_a_time(self):
        self.put()
        first = self.start("renew", PERMIT=TWO, SLOW="1")
        while "PRODUCT_BUNDLE" not in (self.home / "asked").read_text().split("defaults read")[-1]:
            time.sleep(0.02)
        second = self.start("renew", PERMIT=THREE)
        self.assertIn("already locked", second.communicate(timeout=30)[0])
        self.assertEqual(second.returncode, os.EX_TEMPFAIL)
        self.assertIn("Voce is on the iPhone", first.communicate(timeout=30)[0])
        self.assertEqual(self.phone, [TWO])


if __name__ == "__main__":
    unittest.main()
