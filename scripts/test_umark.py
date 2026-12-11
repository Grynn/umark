import subprocess
import sys
import unittest
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


SCRIPT = Path(__file__).with_name("umark.py")


class UmarkCLITest(unittest.TestCase):
    def run_cli(self, *args):
        return subprocess.run(
            [sys.executable, str(SCRIPT), *args],
            capture_output=True,
            text=True,
            check=False,
        )

    def test_provider_link_is_raw_private_and_stable(self):
        args = ("link", "--root", "dropbox", "/Statements/April + May & #1.pdf")
        result = self.run_cli(*args)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        self.assertEqual(
            result.stdout,
            "umark://file?root=dropbox&path=/Statements/April%20%2B%20May%20%26%20%231.pdf\n",
        )
        self.assertEqual(self.run_cli(*args).stdout, result.stdout)

    def test_unicode_local_path_round_trips(self):
        path = "/Users/example/April résumé %#?.pdf"
        result = self.run_cli("link", path)
        self.assertEqual(result.returncode, 0, result.stderr)
        url = urlsplit(result.stdout.strip())
        self.assertEqual((url.scheme, url.netloc, url.fragment), ("umark", "file", ""))
        self.assertEqual(parse_qs(url.query), {"path": [path]})

    def test_invalid_inputs_do_not_print_a_link(self):
        for args in (
            ("link", "relative.pdf"),
            ("link", "--root", "dropbox&path=/other", "/file"),
            ("link", "--root", "icloud", "/../file"),
            ("link", "//file"),
            ("link", "/bad\nfile"),
        ):
            with self.subTest(args=args):
                result = self.run_cli(*args)
                self.assertEqual(result.returncode, 2)
                self.assertEqual(result.stdout, "")


if __name__ == "__main__":
    unittest.main()
