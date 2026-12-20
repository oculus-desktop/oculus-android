/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using OculusAndroid;

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/packages/names", () => {
        assert_true (Packages.valid ("org.lineageos.jelly"));
        foreach (unowned var bad in new string[] { "", "jelly", "-a.b", "a.b;c", "a b.c", "a..b", "a.b\n" }) {
            assert_false (Packages.valid (bad));
        }
    });
    Test.add_func ("/packages/list", () => {
        var apps = Packages.parse_list ("Name: Browser\npackageName: org.lineageos.jelly\ncategories:\n\tx\n"
                                        + "Name: Bad\npackageName: --x\n");
        assert_cmpint (apps.length, CompareOperator.EQ, 1);
        assert_cmpstr (apps[0].name, CompareOperator.EQ, "Browser");
    });
    Test.add_func ("/packages/play-link", () => {
        assert_cmpstr (Packages.from_play_link (" org.x.game "), CompareOperator.EQ, "org.x.game");
        assert_cmpstr (Packages.from_play_link ("https://play.google.com/store/apps/details?hl=en&id=org.x.game&x=1"),
                       CompareOperator.EQ, "org.x.game");
        assert_cmpstr (Packages.from_play_link ("market://details?id=org.x.game"), CompareOperator.EQ, "org.x.game");
        assert_null (Packages.from_play_link ("https://example.com/?id=org.x.game"));
        assert_null (Packages.from_play_link ("market://details?id=--x"));
        assert_null (Packages.from_play_link ("Candy Crush"));
    });
    Test.add_func ("/packages/refusal", () => {
        assert_cmpstr (Packages.from_refusal ("Installing apps needs a parent's permission (org.x.game)"),
                       CompareOperator.EQ, "org.x.game");
        assert_null (Packages.from_refusal ("Installing apps needs a parent's permission (-x)"));
        assert_null (Packages.from_refusal ("Android could not do that"));
    });
    return Test.run ();
}
