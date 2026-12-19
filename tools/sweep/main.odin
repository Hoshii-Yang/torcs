// tools/sweep — headless compatibility sweep over all installed content.
//
// Every track: parse + geometry expansion (segments, total length,
// closure error). Every car: params mapping + conversion to sim
// Car_Params + sanity checks (mass, gears, torque curve, wheels).
// Prints one line per item and a summary; exit code 1 if any hard
// failure. Warnings (suspicious but loadable) do not fail the sweep.
//
// Usage: sweep [--tracks|--cars]
package main

import "core:fmt"
import "core:math"
import "core:os"

import "../../content"
import "../../sim"
import "../../track"
import "../../vehicle"

main :: proc() {
	only := ""
	if len(os.args) > 1 { only = os.args[1] }
	cat := content.scan()
	defer content.destroy(cat)
	fmt.printf("catalog: %d tracks, %d cars\n", len(cat.tracks), len(cat.cars))

	fail := 0
	if only != "--cars" {
		ok, warn := 0, 0
		for t in cat.tracks {
			tr, err := track.load_file(t.xml_path)
			if err != .None {
				fmt.printf("TRACK FAIL %-28s %-10s %v\n", t.id, t.category, err)
				fail += 1
				continue
			}
			note := ""
			if tr.closure_error > 1.0 { note = "WARN closure>1m"; warn += 1 }
			if tr.total_length < 100 { note = "WARN length<100m"; warn += 1 }
			fmt.printf("TRACK ok   %-28s %-10s %4d seg %9.1f m closure %.4f m %s\n",
				t.id, t.category, len(tr.segments), tr.total_length, tr.closure_error, note)
			track.destroy(tr)
			ok += 1
		}
		fmt.printf("tracks: %d ok, %d warn, %d fail\n", ok, warn, len(cat.tracks) - ok)
	}
	if only != "--tracks" {
		ok, warn := 0, 0
		car_fail := 0
		for c in cat.cars {
			v, err := vehicle.load_file(c.xml_path)
			if err != .None {
				fmt.printf("CAR FAIL %-28s %-14s %v\n", c.id, c.category, err)
				car_fail += 1
				continue
			}
			p := sim.from_vehicle(v)
			peak_tq := 0.0
			for i in 0 ..< p.engine.curve_nb_pts {
				peak_tq = max(peak_tq, p.engine.curve_tq[i])
			}
			notes: [dynamic]string
			defer delete(notes)
			if len(v.engine.curve) == 0 { append(&notes, "no-torque-curve") }
			if v.gear_max < 1 { append(&notes, "no-forward-gears") }
			if v.mass < 100 || v.mass > 5000 { append(&notes, "odd-mass") }
			if peak_tq <= 0 { append(&notes, "no-torque") }
			if p.engine.revs_max < 100 { append(&notes, "low-revs-max") }
			for i in 0 ..< 4 {
				if p.wheels[i].tire_width <= 0 || p.wheels[i].mu <= 0 {
					append(&notes, "odd-wheel")
					break
				}
			}
			if c.acc_path == "" { append(&notes, "no-acc-model") }
			hard := v.gear_max < 1 || peak_tq <= 0 || math.is_nan(p.mass)
			if len(notes) > 0 { warn += 1 }
			fmt.printf("CAR %s %-28s %-14s %6.0f kg %d gears peak %5.0f Nm @ %.0f rpm %v\n",
				hard ? "FAIL" : "ok  ", c.id, c.category, p.mass, v.gear_max,
				peak_tq, p.engine.revs_max * 60 / (2 * math.PI), notes[:])
			if hard { car_fail += 1 } else { ok += 1 }
			vehicle.destroy(v)
		}
		fmt.printf("cars: %d ok, %d warn, %d fail\n", ok, warn, car_fail)
		fail += car_fail
	}
	if fail > 0 { os.exit(1) }
}
