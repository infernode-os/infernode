/*
 * sensorbridge — the host's sensors, for devsensor (#Θ, sensor(3)).
 *
 * Per-platform implementations:
 *   emu/Android/sensorbridge.c	SensorManager and BatteryManager, through
 *				android-app/.../InfernodeSensorBridge.kt
 *   emu/iOS/sensorbridge.m	CoreMotion, CMAltimeter, CLHeading,
 *				UIDevice, ProcessInfo
 *   emu/port/sensorbridge-stub.c	every other host: none, unless
 *				$INFERNODE_SENSOR_FAKE gives some (for tests)
 *
 * As locationbridge.h:
 *
 *   1. Device -> bridge: sensorbridge_start(s) when the first reader
 *      opens stream s, sensorbridge_stop(s) when the last closes.  Both
 *      are called from a kproc and must not block: work on another
 *      thread is posted there.  start returns 0, or -1 with the reason
 *      in err.  sensorbridge_present says whether the host has stream
 *      s's sensor; sensorbridge_power fills buf with the power line
 *      (attr=value ..., no newline) and returns its length, -1 if none.
 *
 *   2. Bridge -> device: sensorbridge_post_* for each reading, from any
 *      thread, never blocking.  t is seconds since the epoch.
 */

#ifndef SENSORBRIDGE_H
#define SENSORBRIDGE_H

#ifdef __cplusplus
extern "C" {
#endif

enum
{
	Sheading,	/* the compass */
	Spressure,	/* the barometer */
	Smotion,	/* accelerometer and gyroscope */
	Nsensor,
};

void	sensorbridge_init(void);
int	sensorbridge_present(int s);
int	sensorbridge_start(int s, char *err, int errlen);
void	sensorbridge_stop(int s);
int	sensorbridge_power(char *buf, int n);

/* degrees true (< 0 unknown), degrees magnetic, accuracy in degrees (< 0 unknown) */
void	sensorbridge_post_heading(double t, double heading, double mheading, double acc);
/* hectopascals */
void	sensorbridge_post_pressure(double t, double hpa);
/* m/s² and rad/s, the phone's frame */
void	sensorbridge_post_motion(double t, double ax, double ay, double az, double gx, double gy, double gz);

#ifdef __cplusplus
}
#endif

#endif
