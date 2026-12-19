// stubs.cpp — minimal replacements for the libraries SimuV2.1 core
// links against, so the original sources build headless:
//  - GfParm*: served from the generated car-XML parameter table
//    (gen_params.py; values already converted to SI like the real
//    params layer does).
//  - GfLog*: stderr.
//  - sgMakeCoordMat4: no-op (visual matrix only).
//  - SimCarCollide*: no-ops. collide.cpp (SOLID/plib) is not built;
//    the telemetry scripts run on an open flat plane with no walls
//    and one car, so collision never triggers. SimCarCollideZ in
//    the original also handles ground contact for the body; on a
//    flat plane with the car at rest height it is inactive, which
//    the Odin side mirrors (its collide is simplified likewise).
#include <cstdio>
#include <cstdarg>
#include <cstring>
#include <string>

#include <tgf.h>
#include <track.h>
#include <car.h>
#include <raceman.h>
#include "sim.h"
#include "parm_table.h"

tdble GfParmGetNum(void *, const char *path, const char *key,
                   const char *, tdble deflt) {
    auto it = kParmNums.find(std::string(path) + "|" + key);
    return it == kParmNums.end() ? deflt : it->second;
}

const char *GfParmGetStr(void *, const char *path, const char *key,
                         const char *deflt) {
    auto it = kParmStrs.find(std::string(path) + "|" + key);
    return it == kParmStrs.end() ? deflt : it->second.c_str();
}

int GfParmGetEltNb(void *, const char *path) {
    auto it = kParmElts.find(path);
    return it == kParmElts.end() ? 0 : it->second;
}

// GfLog* macros are empty without TRACE_OUT, nothing to stub.

extern "C" void sgMakeCoordMat4(sgMat4, float, float, float,
                                float, float, float) {}

void SimCarCollideInit(tTrack *) {}
void SimCarCollideShutdown(int) {}
void SimCarCollideConfig(tCar *, tTrack *) {}
void SimCarCollideCars(tSituation *) {}
void SimCarCollideZ(tCar *) {}
void SimCarCollideXYScene(tCar *) {}
void SimCollideRemoveCar(tCar *, int) {}
