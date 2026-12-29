#include "gizmo_shim.h"
#include "imgui.h"
#include "ImGuizmo.h"

extern "C" {

void gz_begin_frame(void) { ImGuizmo::BeginFrame(); }

void gz_set_viewport(void *drawlist, float x, float y, float w, float h, int orthographic) {
    ImGuizmo::SetDrawlist(static_cast<ImDrawList *>(drawlist));
    ImGuizmo::SetRect(x, y, w, h);
    ImGuizmo::SetOrthographic(orthographic != 0);
}

int gz_manipulate(const float *view, const float *projection, int op, int mode, float *matrix, const float *snap) {
    ImGuizmo::OPERATION o = op == GZ_ROTATE ? ImGuizmo::ROTATE : op == GZ_SCALE ? ImGuizmo::SCALE : ImGuizmo::TRANSLATE;
    ImGuizmo::MODE m = mode == GZ_WORLD ? ImGuizmo::WORLD : ImGuizmo::LOCAL;
    return ImGuizmo::Manipulate(view, projection, o, m, matrix, nullptr, snap) ? 1 : 0;
}

int gz_is_over(void) { return ImGuizmo::IsOver() ? 1 : 0; }
int gz_is_using(void) { return ImGuizmo::IsUsing() ? 1 : 0; }

int gz_held_moves_y(void) {
    switch (ImGuizmo::GetActiveHandleType()) {
    case ImGuizmo::MT_MOVE_Y:
    case ImGuizmo::MT_MOVE_YZ:
    case ImGuizmo::MT_MOVE_XY:
    case ImGuizmo::MT_MOVE_SCREEN:
        return 1;
    default:
        return 0;
    }
}

void gz_view_cube(float *view, float length, float x, float y, float w, float h, unsigned int background) {
    ImGuizmo::ViewManipulate(view, length, ImVec2(x, y), ImVec2(w, h), background);
}

int gz_view_cube_hovered(void) { return ImGuizmo::IsViewManipulateHovered() ? 1 : 0; }
int gz_view_cube_using(void) { return ImGuizmo::IsUsingViewManipulate() ? 1 : 0; }

}
