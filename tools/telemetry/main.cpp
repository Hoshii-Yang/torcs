// main.cpp — original SimuV2.1 telemetry harness.
//
// Builds the unmodified Speed Dreams 2.3.0 simuv2.1 core sources
// (minus collide.cpp/simuv21.cpp) against stub GfParm/collide and
// runs fixed open-loop input scripts on a giant flat straight
// segment (asphalt kFriction 1.2 / kRollRes 0.01, matching the
// Odin flat_surface), emitting CSV telemetry identical in format
// to the Odin side (tools/telemetry/odin).
//
// Scripts (500 Hz, cavallo-360, skill PRO, initial GC z = 0.35):
//   accel: clutch-ramp launch, full throttle 10 s, upshift at
//          8300 rpm when shift completed (same as sim drive_test).
//   brake: settle 0.5 s neutral, set v=30 m/s + wheel spin, full
//          brake 5 s in neutral.
//   turn:  accel launch 3 s, steer ramp to 0.10 over 1 s,
//          throttle 0.45, gear frozen, total 10 s.
//   config: dump resolved config values for parameter comparison.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cmath>

#include <tgf.h>
#include <track.h>
#include <car.h>
#include <raceman.h>
#include "sim.h"

static tTrackSurface surface;
static tTrackSeg seg;
static tTrack track;
static tCarElt carElt;
static tSituation sit;
static tCarElt *cars[1];

static const double DT = 0.002;
static const double RPM = 2 * M_PI / 60.0;

static void setup() {
    memset(&surface, 0, sizeof(surface));
    surface.material = "asphalt";
    surface.kFriction = 1.2;
    surface.kFrictionDry = 1.2;
    surface.kRebound = 0.1;
    surface.kRollRes = 0.01;
    surface.kDammage = 1.0;

    memset(&seg, 0, sizeof(seg));
    seg.name = (char *)"flat";
    seg.id = 0;
    seg.type = TR_STR;
    seg.type2 = TR_MAIN;
    seg.length = 20000;
    seg.width = 2000;
    seg.startWidth = seg.endWidth = 2000;
    seg.vertex[TR_SR].x = -10000; seg.vertex[TR_SR].y = -1000;
    seg.vertex[TR_SL].x = -10000; seg.vertex[TR_SL].y = 1000;
    seg.vertex[TR_ER].x = 10000;  seg.vertex[TR_ER].y = -1000;
    seg.vertex[TR_EL].x = 10000;  seg.vertex[TR_EL].y = 1000;
    seg.cos = 1; seg.sin = 0;
    seg.surface = &surface;
    seg.next = seg.prev = &seg;

    memset(&track, 0, sizeof(track));
    memset(&carElt, 0, sizeof(carElt));
    carElt.index = 0;
    carElt._skillLevel = PRO;
    strcpy(carElt._name, "sc-cavallo-360");
    carElt._trkPos.seg = &seg;
    carElt._trkPos.toStart = 10000;
    carElt._trkPos.toRight = 1000;
    carElt._DynGC.pos.z = 0.35; // statGC.z 0.25 + ride height 0.10

    memset(&sit, 0, sizeof(sit));
    sit._ncars = 1;
    sit._raceState = RM_RACE_RUNNING;
    sit._maxDammage = 0;
    cars[0] = &carElt;
    sit.cars = cars;

    SimInit(1, &track);
    SimConfig(&carElt);
}

static tCar *car() { return &SimCarTable[0]; }

static void header() {
    printf("t,x,y,z,yaw,vx,vy,speed,gear,rpm,steer_cmd,steer_angle,"
           "throttle,brake,clutch,spin0,spin1,spin2,spin3,"
           "sx0,sx1,sx2,sx3,sa0,sa1,sa2,sa3,fz0,fz1,fz2,fz3\n");
}

static void row(double t, double steer_cmd) {
    tCar *c = car();
    double vx = c->DynGC.vel.x, vy = c->DynGC.vel.y;
    printf("%.3f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%d,%.3f,%.4f,%.6f,"
           "%.4f,%.4f,%.4f",
           t, c->DynGCg.pos.x, c->DynGCg.pos.y, c->DynGCg.pos.z,
           c->DynGCg.pos.az, vx, vy, sqrt(vx * vx + vy * vy),
           c->transmission.gearbox.gear, c->engine.rads / RPM,
           steer_cmd, c->steer.steer,
           carElt.ctrl.accelCmd, carElt.ctrl.brakeCmd, carElt.ctrl.clutchCmd);
    for (int i = 0; i < 4; i++) printf(",%.6f", c->wheel[i].spinVel);
    for (int i = 0; i < 4; i++) printf(",%.6f", c->wheel[i].sx);
    for (int i = 0; i < 4; i++) printf(",%.6f", c->wheel[i].sa);
    for (int i = 0; i < 4; i++) printf(",%.3f", c->wheel[i].forces.z);
    printf("\n");
}

static void step() {
    SimUpdate(&sit, DT);
    sit.currentTime += DT;
}

// Shared launch/accel control; returns gear command for next step.
// Mirrors sim/drive_test.odin test_straight_line_10s.
static int accel_ctrl(int i, int gear, bool allow_shift) {
    carElt.ctrl.accelCmd = 1;
    carElt.ctrl.brakeCmd = 0;
    carElt.ctrl.clutchCmd = 0;
    carElt.ctrl.steer = 0;
    if (i < 100) {
        carElt.ctrl.accelCmd = 0;
        carElt.ctrl.clutchCmd = 1;
    } else if (i < 600) {
        carElt.ctrl.clutchCmd = 1 - (i - 100) / 500.0;
    }
    carElt.ctrl.gear = gear;
    if (allow_shift && car()->engine.rads > 8300 * RPM && gear < 6 &&
        car()->transmission.gearbox.gear == gear &&
        car()->transmission.clutch.state != CLUTCH_RELEASING) {
        gear += 1;
    }
    return gear;
}

static void run_accel() {
    header();
    int gear = 1;
    for (int i = 0; i < 5000; i++) {
        gear = accel_ctrl(i, gear, true);
        step();
        row((i + 1) * DT, 0);
    }
}

static void run_brake() {
    carElt.ctrl.gear = 0;
    carElt.ctrl.clutchCmd = 1;
    for (int i = 0; i < 250; i++) step();
    tCar *c = car();
    c->DynGCg.vel.x = 30;
    c->DynGC.vel.x = 30;
    for (int i = 0; i < 4; i++) {
        double spin = 30 / c->wheel[i].radius;
        c->wheel[i].spinVel = spin;
        c->wheel[i].prespinVel = spin;
        // Odin side also sets axis_in.spin_vel; original equivalent
        // is the wheel in/feedBack axis spin velocities.
        c->wheel[i].in.spinVel = spin;
        c->wheel[i].feedBack.spinVel = spin;
    }
    double x0 = c->DynGCg.pos.x;
    header();
    carElt.ctrl.brakeCmd = 1;
    for (int i = 0; i < 2500; i++) {
        step();
        // report x relative to brake start
        double save = car()->DynGCg.pos.x;
        car()->DynGCg.pos.x = save - x0;
        row((i + 1) * DT, 0);
        car()->DynGCg.pos.x = save;
    }
}

static void run_turn() {
    header();
    int gear = 1;
    for (int i = 0; i < 5000; i++) {
        double steer = 0;
        if (i < 1500) {
            gear = accel_ctrl(i, gear, true);
        } else {
            carElt.ctrl.accelCmd = 0.45;
            carElt.ctrl.brakeCmd = 0;
            carElt.ctrl.clutchCmd = 0;
            carElt.ctrl.gear = gear;
            double f = (i - 1500) / 500.0;
            if (f > 1) f = 1;
            steer = 0.10 * f;
            carElt.ctrl.steer = steer;
        }
        step();
        row((i + 1) * DT, steer);
    }
}

static void dump_config() {
    tCar *c = car();
    printf("mass %.10g\n", c->mass);
    printf("statGC %.10g %.10g %.10g\n", c->statGC.x, c->statGC.y, c->statGC.z);
    printf("Iinv %.10g %.10g %.10g\n", c->Iinv.x, c->Iinv.y, c->Iinv.z);
    printf("wheelbase %.10g wheeltrack %.10g\n", c->wheelbase, c->wheeltrack);
    printf("engine revsLimiter %.10g revsMax %.10g tickover %.10g I %.10g "
           "brakeCoeff %.10g brakeLinCoeff %.10g maxTq %.10g\n",
           c->engine.revsLimiter, c->engine.revsMax, c->engine.tickover,
           c->engine.I, c->engine.brakeCoeff, c->engine.brakeLinCoeff,
           c->engine.curve.maxTq);
    for (int i = 0; i < c->engine.curve.nbPts; i++)
        printf("curve %d rads %.10g a %.10g b %.10g\n", i,
               c->engine.curve.data[i].rads, c->engine.curve.data[i].a,
               c->engine.curve.data[i].b);
    for (int i = 0; i < MAX_GEARS; i++)
        printf("gear %d overallRatio %.10g driveI %.10g freeI %.10g eff %.10g\n",
               i - 1, c->transmission.overallRatio[i],
               c->transmission.driveI[i], c->transmission.freeI[i],
               c->transmission.gearEff[i]);
    printf("steer lock %.10g maxSpeed %.10g\n", c->steer.steerLock, c->steer.maxSpeed);
    printf("brake rep %.10g coeff %.10g ebrake %.10g\n",
           c->brkSyst.rep, c->brkSyst.coeff, c->brkSyst.ebrake_pressure);
    printf("aero drag %.10g lift %.10g %.10g\n", c->aero.drag,
           c->aero.lift[0], c->aero.lift[1]);
    for (int i = 0; i < 4; i++) {
        tWheel *w = &c->wheel[i];
        printf("wheel %d radius %.10g mu %.10g I %.10g mass %.10g weight0 %.10g "
               "staticPos %.10g %.10g rideHeight %.10g\n",
               i, w->radius, w->mu, w->I, w->mass, w->weight0,
               w->staticPos.x, w->staticPos.y, w->rideHeight);
        printf("wheel %d susp k %.10g f0 %.10g x0 %.10g xMax %.10g "
               "bumpC1 %.10g reboundC1 %.10g\n",
               i, w->susp.spring.K, w->susp.spring.F0, w->susp.spring.x0,
               w->susp.spring.xMax, w->susp.damper.bump.C1,
               w->susp.damper.rebound.C1);
        printf("wheel %d brake coeff %.10g radius %.10g I %.10g\n",
               i, w->brake.coeff, w->brake.radius, w->brake.I);
        printf("wheel %d pacejka mfC %.10g mfB %.10g mfE %.10g lfK %.10g opLoad %.10g\n",
               i, w->mfC, w->mfB, w->mfE, w->lfK, w->opLoad);
    }
    tDifferential *d = &c->transmission.differential[TRANS_REAR_DIFF];
    printf("reardiff type %d ratio %.10g eff %.10g bias %.10g dTqMin %.10g "
           "dTqMax %.10g dSlipMax %.10g lockInputTq %.10g viscosity %.10g\n",
           d->type, d->ratio, d->efficiency, d->bias, d->dTqMin, d->dTqMax,
           d->dSlipMax, d->lockInputTq, d->viscosity);
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: %s accel|brake|turn|config\n", argv[0]);
        return 1;
    }
    setup();
    if (!strcmp(argv[1], "accel")) run_accel();
    else if (!strcmp(argv[1], "brake")) run_brake();
    else if (!strcmp(argv[1], "turn")) run_turn();
    else if (!strcmp(argv[1], "config")) dump_config();
    else { fprintf(stderr, "unknown script %s\n", argv[1]); return 1; }
    return 0;
}
