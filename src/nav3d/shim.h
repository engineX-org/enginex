/* Positions are 3 floats (x, y, z), y up, in meters. A NavMesh3D is read-only once loaded and may be
 * shared by threads; a NavQuery is not thread-safe: use one per thread. */
#ifndef ENGINE_NAV_SHIM_H
#define ENGINE_NAV_SHIM_H
#ifdef __cplusplus
extern "C" {
#endif

typedef struct NavMesh3D NavMesh3D;
typedef struct NavQuery NavQuery;

enum {
    NAV_OK = 0,
    NAV_ERR_NO_GEOMETRY = 1,
    NAV_ERR_BAD_SETTINGS = 2,
    NAV_ERR_BUILD = 3,
    NAV_ERR_NO_WALKABLE = 4,
    NAV_ERR_BAD_BLOB = 5,
    NAV_ERR_OUT_OF_MEMORY = 6
};

enum { NAV_PATH_FOUND = 0, NAV_PATH_PARTIAL = 1, NAV_PATH_OFF_MESH = -1, NAV_PATH_FAILED = -2 };

typedef struct NavBakeSettings {
    float cell_size;
    float cell_height;
    float agent_radius;
    float agent_height;
    float max_climb;
    /* Cosine of the steepest walkable slope: a triangle whose normal has a y above it is walkable. */
    float walkable_cos;
    float min_region_size;
    float merge_region_size;
    float edge_max_len;
    float edge_max_error;
    float detail_sample_dist;
    float detail_sample_error;
} NavBakeSettings;

/* Bakes `tri_count` triangles (counter-clockwise seen from above for a floor) into a blob that
 * `nav_mesh_load` reads. The blob is allocated by the shim; free it with `nav_blob_free`. */
int nav_bake(const float *verts, int vert_count, const int *tris, int tri_count, const NavBakeSettings *settings,
             unsigned char **blob, int *blob_size, int *poly_count);
void nav_blob_free(unsigned char *blob);

/* Copies and checks `blob` (size, checksum, Detour header). Null with `*err` set when it is not a navigation mesh. */
NavMesh3D *nav_mesh_load(const unsigned char *blob, int size, int *err);
void nav_mesh_free(NavMesh3D *mesh);
int nav_mesh_poly_count(const NavMesh3D *mesh);

/* The outline of polygon `index` (0 to nav_mesh_poly_count - 1): its corners in order around the polygon,
 * 3 floats each, up to `max_verts` (a polygon has at most 6). Returns how many were written; 0 for an
 * index out of range. */
int nav_mesh_poly_verts(const NavMesh3D *mesh, int index, float *verts, int max_verts);

/* The mesh must outlive its queries. */
NavQuery *nav_query_new(const NavMesh3D *mesh);
void nav_query_free(NavQuery *query);

/* The straight path from `start` to `end`. Both points snap to the
 * nearest polygon inside `extents` (half sizes of a box around the point). Writes up to `max_corners`
 * corners to `corners` (3 floats each) and their count to `*count`. Returns NAV_PATH_FOUND,
 * NAV_PATH_PARTIAL (the path ends at the point of the mesh nearest to `end` that `start` reaches),
 * NAV_PATH_OFF_MESH (a point has no polygon in reach) or NAV_PATH_FAILED. */
int nav_find_path(NavQuery *query, const float *start, const float *end, const float *extents, float *corners,
                  int max_corners, int *count);

int nav_nearest_point(NavQuery *query, const float *point, const float *extents, float *out);

/* A ray along the ground from `start` to `end`. Returns 1 and the hit point when it meets the edge of the
 * mesh, 0 when it does not, -1 when `start` is off the mesh. */
int nav_raycast(NavQuery *query, const float *start, const float *end, const float *extents, float *hit);

#ifdef __cplusplus
}
#endif
#endif
