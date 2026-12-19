// Minimal plib/sg.h stub for the telemetry harness: only the types
// and the one function the SimuV2.1 core (minus collide.cpp) uses.
// sgMakeCoordMat4 is a no-op in stubs.cpp (visual matrix only).
#ifndef _STUB_PLIB_SG_H_
#define _STUB_PLIB_SG_H_

typedef float sgVec2[2];
typedef float sgVec3[3];
typedef float sgMat4[4][4];

#ifdef __cplusplus
extern "C" {
#endif
void sgMakeCoordMat4(sgMat4 mat, float x, float y, float z,
                     float h, float p, float r);
#ifdef __cplusplus
}
#endif

#endif
