"use strict";

(async function () {
    const guideRoot = new URL(path_to_root, location.href);
    const page = location.href.slice(guideRoot.href.length);
    const versionRoot = new URL("../", guideRoot);

    async function versionsAt(siteRoot) {
        try {
            const response = await fetch(new URL("versions.json", siteRoot));
            return response.ok ? await response.json() : null;
        } catch {
            return null;
        }
    }

    let siteRoot = versionRoot;
    let current = "main";
    let versions = await versionsAt(siteRoot);
    if (versions === null) {
        siteRoot = new URL("../", versionRoot);
        current = versionRoot.pathname.slice(siteRoot.pathname.length, -1);
        versions = await versionsAt(siteRoot);
    }
    if (versions === null || versions.length < 2 || !versions.includes(current)) return;

    const guideOf = (version) => new URL(version === "main" ? "guide/" : version + "/guide/", siteRoot);

    const picker = document.createElement("select");
    picker.className = "ex-versions";
    picker.setAttribute("aria-label", "Docs version");
    picker.title = "Docs version";
    for (const version of versions) {
        picker.add(new Option(version, version, version === current, version === current));
    }
    picker.addEventListener("change", async () => {
        const home = guideOf(picker.value);
        const target = new URL(page, home);
        const found = await fetch(target, { method: "HEAD" }).then((response) => response.ok, () => false);
        location.href = found ? target.href : home.href;
    });
    document.querySelector("#mdbook-menu-bar .right-buttons").prepend(picker);

    if (current !== "main") {
        const note = document.createElement("p");
        note.className = "ex-version-note";
        note.textContent = "These are the docs of " + current + ". Pick main in the menu bar for the docs of the latest code.";
        document.querySelector("#mdbook-content main").prepend(note);
    }
})();
