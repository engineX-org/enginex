#include "shim.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "DetourNavMesh.h"
#include "DetourNavMeshBuilder.h"
#include "DetourNavMeshQuery.h"
#include "Recast.h"
#include "RecastAlloc.h"

namespace {

const unsigned char kPolyWalk = 1;
const int kMaxPathPolys = 256;
const int kMaxQueryNodes = 4096;
const unsigned int kBlobMagic = 0x4e415645u;
const unsigned int kBlobVersion = 1;

struct BlobHeader {
    unsigned int magic;
    unsigned int version;
    unsigned int payload_size;
    unsigned int reserved;
    unsigned long long checksum;
};

unsigned long long fnv1a(const unsigned char *p, unsigned int n) {
    unsigned long long h = 0xcbf29ce484222325ull;
    for (unsigned int i = 0; i < n; i++) {
        h ^= p[i];
        h *= 0x100000001b3ull;
    }
    return h;
}

struct Heightfield {
    rcHeightfield *p = rcAllocHeightfield();
    ~Heightfield() { rcFreeHeightField(p); }
};
struct Compact {
    rcCompactHeightfield *p = rcAllocCompactHeightfield();
    ~Compact() { rcFreeCompactHeightfield(p); }
};
struct Contours {
    rcContourSet *p = rcAllocContourSet();
    ~Contours() { rcFreeContourSet(p); }
};
struct PolyMesh {
    rcPolyMesh *p = rcAllocPolyMesh();
    ~PolyMesh() { rcFreePolyMesh(p); }
};
struct PolyDetail {
    rcPolyMeshDetail *p = rcAllocPolyMeshDetail();
    ~PolyDetail() { rcFreePolyMeshDetail(p); }
};

}  // namespace

struct NavMesh3D {
    dtNavMesh *mesh;
};

/* Stable replacement for qsort: libc sorts order equal items differently across systems. */
extern "C" void nav_qsort(void *base, size_t count, size_t width, int (*compare)(const void *, const void *)) {
    if (count < 2) return;
    unsigned char *items = (unsigned char *)base;
    unsigned char *scratch = (unsigned char *)malloc(count * width);
    if (!scratch) {
        for (size_t i = 1; i < count; i++) {
            for (size_t j = i; j > 0 && compare(items + j * width, items + (j - 1) * width) < 0; j--) {
                for (size_t b = 0; b < width; b++) {
                    unsigned char t = items[j * width + b];
                    items[j * width + b] = items[(j - 1) * width + b];
                    items[(j - 1) * width + b] = t;
                }
            }
        }
        return;
    }
    unsigned char *from = items;
    unsigned char *to = scratch;
    for (size_t run = 1; run < count; run *= 2) {
        for (size_t lo = 0; lo < count; lo += 2 * run) {
            size_t mid = lo + run < count ? lo + run : count;
            size_t hi = lo + 2 * run < count ? lo + 2 * run : count;
            size_t i = lo, j = mid, k = lo;
            while (i < mid && j < hi) {
                if (compare(from + j * width, from + i * width) < 0)
                    memcpy(to + (k++) * width, from + (j++) * width, width);
                else
                    memcpy(to + (k++) * width, from + (i++) * width, width);
            }
            while (i < mid) memcpy(to + (k++) * width, from + (i++) * width, width);
            while (j < hi) memcpy(to + (k++) * width, from + (j++) * width, width);
        }
        unsigned char *t = from;
        from = to;
        to = t;
    }
    if (from != items) memcpy(items, from, count * width);
    free(scratch);
}

struct NavQuery {
    dtNavMeshQuery *query;
};

extern "C" int nav_bake(const float *verts, int vert_count, const int *tris, int tri_count, const NavBakeSettings *s,
                        unsigned char **out_blob, int *out_size, int *out_polys) {
    *out_blob = 0;
    *out_size = 0;
    *out_polys = 0;
    if (vert_count <= 0 || tri_count <= 0) return NAV_ERR_NO_GEOMETRY;
    if (!(s->cell_size > 0) || !(s->cell_height > 0) || !(s->agent_radius >= 0) || !(s->agent_height > 0) ||
        !(s->max_climb >= 0))
        return NAV_ERR_BAD_SETTINGS;

    rcContext ctx(false);
    rcConfig cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.cs = s->cell_size;
    cfg.ch = s->cell_height;
    cfg.walkableHeight = (int)ceilf(s->agent_height / cfg.ch);
    cfg.walkableClimb = (int)floorf(s->max_climb / cfg.ch);
    cfg.walkableRadius = (int)ceilf(s->agent_radius / cfg.cs);
    cfg.maxEdgeLen = (int)(s->edge_max_len / cfg.cs);
    cfg.maxSimplificationError = s->edge_max_error;
    cfg.minRegionArea = (int)rcSqr(s->min_region_size);
    cfg.mergeRegionArea = (int)rcSqr(s->merge_region_size);
    cfg.maxVertsPerPoly = 6;
    cfg.detailSampleDist = s->detail_sample_dist < 0.9f ? 0 : cfg.cs * s->detail_sample_dist;
    cfg.detailSampleMaxError = cfg.ch * s->detail_sample_error;
    rcCalcBounds(verts, vert_count, cfg.bmin, cfg.bmax);
    rcCalcGridSize(cfg.bmin, cfg.bmax, cfg.cs, &cfg.width, &cfg.height);
    if (cfg.width <= 0 || cfg.height <= 0 || cfg.width > 4096 || cfg.height > 4096) return NAV_ERR_BAD_SETTINGS;

    Heightfield hf;
    if (!hf.p || !rcCreateHeightfield(&ctx, *hf.p, cfg.width, cfg.height, cfg.bmin, cfg.bmax, cfg.cs, cfg.ch))
        return NAV_ERR_OUT_OF_MEMORY;

    unsigned char *areas = (unsigned char *)rcAlloc((size_t)tri_count, RC_ALLOC_TEMP);
    if (!areas) return NAV_ERR_OUT_OF_MEMORY;
    for (int i = 0; i < tri_count; i++) {
        const float *a = &verts[tris[i * 3 + 0] * 3];
        const float *b = &verts[tris[i * 3 + 1] * 3];
        const float *c = &verts[tris[i * 3 + 2] * 3];
        float e0[3], e1[3], n[3];
        rcVsub(e0, b, a);
        rcVsub(e1, c, a);
        rcVcross(n, e0, e1);
        rcVnormalize(n);
        areas[i] = n[1] > s->walkable_cos ? RC_WALKABLE_AREA : RC_NULL_AREA;
    }
    bool ok = rcRasterizeTriangles(&ctx, verts, vert_count, tris, areas, tri_count, *hf.p, cfg.walkableClimb);
    rcFree(areas);
    if (!ok) return NAV_ERR_BUILD;

    rcFilterLowHangingWalkableObstacles(&ctx, cfg.walkableClimb, *hf.p);
    rcFilterLedgeSpans(&ctx, cfg.walkableHeight, cfg.walkableClimb, *hf.p);
    rcFilterWalkableLowHeightSpans(&ctx, cfg.walkableHeight, *hf.p);

    Compact chf;
    if (!chf.p || !rcBuildCompactHeightfield(&ctx, cfg.walkableHeight, cfg.walkableClimb, *hf.p, *chf.p))
        return NAV_ERR_BUILD;
    if (!rcErodeWalkableArea(&ctx, cfg.walkableRadius, *chf.p)) return NAV_ERR_BUILD;
    if (!rcBuildDistanceField(&ctx, *chf.p)) return NAV_ERR_BUILD;
    if (!rcBuildRegions(&ctx, *chf.p, 0, cfg.minRegionArea, cfg.mergeRegionArea)) return NAV_ERR_BUILD;

    Contours cset;
    if (!cset.p || !rcBuildContours(&ctx, *chf.p, cfg.maxSimplificationError, cfg.maxEdgeLen, *cset.p))
        return NAV_ERR_BUILD;
    PolyMesh pmesh;
    if (!pmesh.p || !rcBuildPolyMesh(&ctx, *cset.p, cfg.maxVertsPerPoly, *pmesh.p)) return NAV_ERR_BUILD;
    if (pmesh.p->npolys == 0) return NAV_ERR_NO_WALKABLE;
    PolyDetail dmesh;
    if (!dmesh.p ||
        !rcBuildPolyMeshDetail(&ctx, *pmesh.p, *chf.p, cfg.detailSampleDist, cfg.detailSampleMaxError, *dmesh.p))
        return NAV_ERR_BUILD;

    for (int i = 0; i < pmesh.p->npolys; i++) {
        if (pmesh.p->areas[i] == RC_WALKABLE_AREA) pmesh.p->flags[i] = kPolyWalk;
    }

    dtNavMeshCreateParams params;
    memset(&params, 0, sizeof(params));
    params.verts = pmesh.p->verts;
    params.vertCount = pmesh.p->nverts;
    params.polys = pmesh.p->polys;
    params.polyAreas = pmesh.p->areas;
    params.polyFlags = pmesh.p->flags;
    params.polyCount = pmesh.p->npolys;
    params.nvp = pmesh.p->nvp;
    params.detailMeshes = dmesh.p->meshes;
    params.detailVerts = dmesh.p->verts;
    params.detailVertsCount = dmesh.p->nverts;
    params.detailTris = dmesh.p->tris;
    params.detailTriCount = dmesh.p->ntris;
    params.walkableHeight = s->agent_height;
    params.walkableRadius = s->agent_radius;
    params.walkableClimb = s->max_climb;
    rcVcopy(params.bmin, pmesh.p->bmin);
    rcVcopy(params.bmax, pmesh.p->bmax);
    params.cs = cfg.cs;
    params.ch = cfg.ch;
    params.buildBvTree = true;

    unsigned char *data = 0;
    int data_size = 0;
    if (!dtCreateNavMeshData(&params, &data, &data_size)) return NAV_ERR_BUILD;

    unsigned char *blob = (unsigned char *)dtAlloc(sizeof(BlobHeader) + (size_t)data_size, DT_ALLOC_PERM);
    if (!blob) {
        dtFree(data);
        return NAV_ERR_OUT_OF_MEMORY;
    }
    BlobHeader h;
    memset(&h, 0, sizeof(h));
    h.magic = kBlobMagic;
    h.version = kBlobVersion;
    h.payload_size = (unsigned int)data_size;
    h.checksum = fnv1a(data, (unsigned int)data_size);
    memcpy(blob, &h, sizeof(h));
    memcpy(blob + sizeof(h), data, (size_t)data_size);
    dtFree(data);
    *out_blob = blob;
    *out_size = (int)(sizeof(BlobHeader) + (size_t)data_size);
    *out_polys = pmesh.p->npolys;
    return NAV_OK;
}

extern "C" void nav_blob_free(unsigned char *blob) { dtFree(blob); }

extern "C" NavMesh3D *nav_mesh_load(const unsigned char *blob, int size, int *err) {
    *err = NAV_ERR_BAD_BLOB;
    if (!blob || size < (int)sizeof(BlobHeader)) return 0;
    BlobHeader h;
    memcpy(&h, blob, sizeof(h));
    if (h.magic != kBlobMagic || h.version != kBlobVersion) return 0;
    if ((unsigned long long)h.payload_size + sizeof(BlobHeader) != (unsigned long long)size) return 0;
    if (fnv1a(blob + sizeof(h), h.payload_size) != h.checksum) return 0;

    unsigned char *data = (unsigned char *)dtAlloc(h.payload_size, DT_ALLOC_PERM);
    dtNavMesh *mesh = dtAllocNavMesh();
    NavMesh3D *out = (NavMesh3D *)dtAlloc(sizeof(NavMesh3D), DT_ALLOC_PERM);
    if (!data || !mesh || !out) {
        dtFree(data);
        dtFreeNavMesh(mesh);
        dtFree(out);
        *err = NAV_ERR_OUT_OF_MEMORY;
        return 0;
    }
    memcpy(data, blob + sizeof(h), h.payload_size);
    if (dtStatusFailed(mesh->init(data, (int)h.payload_size, DT_TILE_FREE_DATA))) {
        dtFree(data);
        dtFreeNavMesh(mesh);
        dtFree(out);
        return 0;
    }
    out->mesh = mesh;
    *err = NAV_OK;
    return out;
}

extern "C" void nav_mesh_free(NavMesh3D *m) {
    if (!m) return;
    dtFreeNavMesh(m->mesh);
    dtFree(m);
}

extern "C" int nav_mesh_poly_count(const NavMesh3D *m) {
    const dtNavMesh *mesh = m->mesh;
    int n = 0;
    for (int i = 0; i < mesh->getMaxTiles(); i++) {
        const dtMeshTile *t = mesh->getTile(i);
        if (t && t->header) n += t->header->polyCount;
    }
    return n;
}

extern "C" int nav_mesh_poly_verts(const NavMesh3D *m, int index, float *verts, int max_verts) {
    const dtNavMesh *mesh = m->mesh;
    if (index < 0) return 0;
    for (int i = 0; i < mesh->getMaxTiles(); i++) {
        const dtMeshTile *t = mesh->getTile(i);
        if (!t || !t->header) continue;
        if (index >= t->header->polyCount) {
            index -= t->header->polyCount;
            continue;
        }
        const dtPoly *p = &t->polys[index];
        int n = p->vertCount < max_verts ? p->vertCount : max_verts;
        for (int k = 0; k < n; k++) memcpy(verts + k * 3, &t->verts[p->verts[k] * 3], 3 * sizeof(float));
        return n;
    }
    return 0;
}

extern "C" NavQuery *nav_query_new(const NavMesh3D *m) {
    dtNavMeshQuery *q = dtAllocNavMeshQuery();
    NavQuery *out = (NavQuery *)dtAlloc(sizeof(NavQuery), DT_ALLOC_PERM);
    if (!q || !out || dtStatusFailed(q->init(m->mesh, kMaxQueryNodes))) {
        dtFreeNavMeshQuery(q);
        dtFree(out);
        return 0;
    }
    out->query = q;
    return out;
}

extern "C" void nav_query_free(NavQuery *q) {
    if (!q) return;
    dtFreeNavMeshQuery(q->query);
    dtFree(q);
}

extern "C" int nav_find_path(NavQuery *nq, const float *start, const float *end, const float *extents, float *corners,
                             int max_corners, int *count) {
    *count = 0;
    dtNavMeshQuery *q = nq->query;
    dtQueryFilter filter;
    dtPolyRef sref = 0, eref = 0;
    float spt[3], ept[3];
    q->findNearestPoly(start, extents, &filter, &sref, spt);
    q->findNearestPoly(end, extents, &filter, &eref, ept);
    if (!sref || !eref) return NAV_PATH_OFF_MESH;

    dtPolyRef polys[kMaxPathPolys];
    int npolys = 0;
    if (dtStatusFailed(q->findPath(sref, eref, spt, ept, &filter, polys, &npolys, kMaxPathPolys)) || npolys == 0)
        return NAV_PATH_FAILED;
    bool partial = polys[npolys - 1] != eref;
    float goal[3] = {ept[0], ept[1], ept[2]};
    if (partial) q->closestPointOnPoly(polys[npolys - 1], ept, goal, 0);
    if (dtStatusFailed(q->findStraightPath(spt, goal, polys, npolys, corners, 0, 0, count, max_corners, 0)))
        return NAV_PATH_FAILED;
    return partial ? NAV_PATH_PARTIAL : NAV_PATH_FOUND;
}

extern "C" int nav_nearest_point(NavQuery *nq, const float *point, const float *extents, float *out) {
    dtQueryFilter filter;
    dtPolyRef ref = 0;
    nq->query->findNearestPoly(point, extents, &filter, &ref, out);
    return ref != 0;
}

extern "C" int nav_raycast(NavQuery *nq, const float *start, const float *end, const float *extents, float *hit) {
    dtNavMeshQuery *q = nq->query;
    dtQueryFilter filter;
    dtPolyRef sref = 0;
    float spt[3];
    q->findNearestPoly(start, extents, &filter, &sref, spt);
    if (!sref) return -1;
    float t = 0, normal[3];
    dtPolyRef path[16];
    int n = 0;
    if (dtStatusFailed(q->raycast(sref, spt, end, &filter, &t, normal, path, &n, 16))) return -1;
    if (t > 1.0f) return 0;
    for (int i = 0; i < 3; i++) hit[i] = spt[i] + (end[i] - spt[i]) * t;
    return 1;
}
