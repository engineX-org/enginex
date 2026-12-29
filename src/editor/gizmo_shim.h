/* The part of ImGuizmo the editor uses, as a C interface (dcimgui is C, ImGuizmo is C++). Matrices are
 * 16 floats, column-major, and `view` / `projection` are the ones the 3D renderer draws with. */
#ifndef ENGINE_GIZMO_SHIM_H
#define ENGINE_GIZMO_SHIM_H
#ifdef __cplusplus
extern "C" {
#endif

enum { GZ_TRANSLATE = 0, GZ_ROTATE = 1, GZ_SCALE = 2 };
enum { GZ_LOCAL = 0, GZ_WORLD = 1 };

/* Once per frame, after the ImGui frame began and before any other call. */
void gz_begin_frame(void);
/* Where the gizmo draws and which part of the window is its viewport. `drawlist` is an ImDrawList*. */
void gz_set_viewport(void *drawlist, float x, float y, float w, float h, int orthographic);
/* Edits `matrix` (the object's world matrix) in place; returns 1 while the user changes it. `snap` is
 * null or three steps: units, degrees or a scale factor, by `op`. */
int gz_manipulate(const float *view, const float *projection, int op, int mode, float *matrix, const float *snap);
/* The pointer is over a handle of the gizmo, or a handle is held. */
int gz_is_over(void);
/* A handle is held (the drag is in progress). */
int gz_is_using(void);
/* The held handle is a translate handle that moves along the gizmo's y axis: the Y arrow, the YZ or
 * XY plane, or the screen plane. */
int gz_held_moves_y(void);
/* The view cube: `view` is changed in place when the user clicks or drags it. `length` is the distance
 * of the camera to the point it orbits. */
void gz_view_cube(float *view, float length, float x, float y, float w, float h, unsigned int background);
int gz_view_cube_hovered(void);
int gz_view_cube_using(void);

#ifdef __cplusplus
}
#endif
#endif
