from pathlib import Path
import tempfile
import unittest

from release import check_build, feed_items, version_number


class ReleaseTests(unittest.TestCase):
    def test_marketing_versions_sort_numerically(self):
        self.assertGreater(version_number("1.10.0"), version_number("1.9.12"))
        for value in ["1.0", "v1.2.3", "1.2.3/extra", "01.2.3"]:
            with self.subTest(value=value), self.assertRaises(ValueError):
                version_number(value)

    def test_build_must_exceed_all_published_items(self):
        check_build(3, {})
        check_build(11, {10: None, 2: None})
        for build in [9, 10]:
            with self.subTest(build=build), self.assertRaises(ValueError):
                check_build(build, {10: None, 2: None})

    def test_reads_namespaced_feed_and_rejects_incomplete_history(self):
        item = """<item><s:version>3</s:version><s:shortVersionString>0.3.0</s:shortVersionString>
                  <enclosure url="https://example.org/update.zip" s:edSignature="fixture"/></item>"""
        with tempfile.TemporaryDirectory() as tmp:
            feed = Path(tmp) / "appcast.xml"

            def write(items):
                feed.write_text('<rss xmlns:s="http://www.andymatuschak.org/xml-namespaces/sparkle">'
                                f'<channel>{items}</channel></rss>')

            write(item)
            self.assertEqual(feed_items(feed), {3: ("0.3.0", "https://example.org/update.zip", "fixture")})
            for invalid in ["", item + item, item.replace(">3<", ">dev<"), item.replace("s:edSignature", "other")]:
                write(invalid)
                with self.subTest(invalid=invalid), self.assertRaises((KeyError, ValueError)):
                    feed_items(feed)
