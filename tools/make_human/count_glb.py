import json, struct, sys
d = open(sys.argv[1], "rb").read()
n = struct.unpack("<I", d[12:16])[0]
j = json.loads(d[20:20 + n])
print("file MB:", round(len(d) / 1e6, 2))
print("skins (joints):", [len(s["joints"]) for s in j.get("skins", [])])
for m in j.get("meshes", []):
    t = [len(p.get("targets", [])) for p in m["primitives"]]
    print("mesh", m.get("name"), "prims", len(m["primitives"]), "targets", t)
acc = j["accessors"]
tri = sum(acc[p["indices"]]["count"] // 3 for m in j["meshes"] for p in m["primitives"] if "indices" in p)
print("triangles:", tri, "images:", len(j.get("images", [])))
for a in j.get("animations", []):
    paths = {}
    for c in a["channels"]:
        paths[c["target"]["path"]] = paths.get(c["target"]["path"], 0) + 1
    print("animation", a.get("name"), paths)
names = j["meshes"][0].get("extras", {}).get("targetNames", [])
print("target names:", names[:6], "...", len(names))
joints1 = [("JOINTS_1" in p["attributes"]) for m in j["meshes"] for p in m["primitives"]]
print("primitives with JOINTS_1:", sum(joints1), "of", len(joints1))
