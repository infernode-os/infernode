/*
 * sensorbridge — iOS: CLLocationManager's heading, CMAltimeter's
 * pressure, CMMotionManager's accelerometer and gyroscope, UIDevice's
 * battery and ProcessInfo's thermal state and low power mode, for
 * devsensor (#Θ, sensor(3); sensorbridge.h).
 *
 * Every CoreMotion and CoreLocation call is made on the main queue:
 * start and stop post there and return, as locationbridge.m does.  The
 * power line is made on the main queue too (UIDevice is the main
 * thread's) and kept; a read takes what is kept, waiting at most a
 * second for the first.
 */

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreLocation/CoreLocation.h>
#import <CoreMotion/CoreMotion.h>
#include <dispatch/dispatch.h>
#include "sensorbridge.h"

@interface InfernodeHeadingDelegate : NSObject <CLLocationManagerDelegate>
@end

static CLLocationManager *headingmgr;		/* main queue only */
static InfernodeHeadingDelegate *headingdel;
static CMAltimeter *altimeter;
static CMMotionManager *motionmgr;
static NSOperationQueue *motionq;
static char powerline[128];			/* under powerlock */
static int havepower;
static NSLock *powerlock;

static double
now(void)
{
	return [[NSDate date] timeIntervalSince1970];
}

@implementation InfernodeHeadingDelegate
- (void)locationManager:(CLLocationManager *)m didUpdateHeading:(CLHeading *)h
{
	if(h.headingAccuracy < 0)
		return;
	sensorbridge_post_heading(now(), h.trueHeading, h.magneticHeading, h.headingAccuracy);
}
- (BOOL)locationManagerShouldDisplayHeadingCalibration:(CLLocationManager *)m
{
	return NO;
}
@end

static void
refreshpower(void)
{
	UIDevice *d = [UIDevice currentDevice];
	NSProcessInfo *pi = [NSProcessInfo processInfo];
	const char *th = "nominal";
	char buf[128];

	d.batteryMonitoringEnabled = YES;
	switch(pi.thermalState){
	case NSProcessInfoThermalStateFair:	th = "fair"; break;
	case NSProcessInfoThermalStateSerious:	th = "serious"; break;
	case NSProcessInfoThermalStateCritical:	th = "critical"; break;
	default: break;
	}
	snprintf(buf, sizeof buf, "battery=%.2f charging=%s thermal=%s lowpower=%s",
		d.batteryLevel < 0 ? 0.0 : d.batteryLevel,
		d.batteryState == UIDeviceBatteryStateCharging || d.batteryState == UIDeviceBatteryStateFull ? "yes" : "no",
		th, pi.lowPowerModeEnabled ? "yes" : "no");
	[powerlock lock];
	memcpy(powerline, buf, sizeof powerline);
	havepower = 1;
	[powerlock unlock];
}

void
sensorbridge_init(void)
{
	powerlock = [[NSLock alloc] init];
	dispatch_async(dispatch_get_main_queue(), ^{ refreshpower(); });
}

int
sensorbridge_present(int s)
{
	switch(s){
	case Sheading:
		return [CLLocationManager headingAvailable];
	case Spressure:
		return [CMAltimeter isRelativeAltitudeAvailable];
	case Smotion:
		return [[[CMMotionManager alloc] init] isAccelerometerAvailable];
	}
	return 0;
}

int
sensorbridge_start(int s, char *err, int errlen)
{
	(void)err;
	(void)errlen;
	dispatch_async(dispatch_get_main_queue(), ^{
		switch(s){
		case Sheading:
			if(headingmgr == nil){
				headingmgr = [[CLLocationManager alloc] init];
				headingdel = [[InfernodeHeadingDelegate alloc] init];
				headingmgr.delegate = headingdel;
				headingmgr.headingFilter = 1.0;
			}
			[headingmgr startUpdatingHeading];
			break;
		case Spressure:
			if(altimeter == nil)
				altimeter = [[CMAltimeter alloc] init];
			[altimeter startRelativeAltitudeUpdatesToQueue:[NSOperationQueue mainQueue]
				withHandler:^(CMAltitudeData *d, NSError *e){
					if(d != nil)
						sensorbridge_post_pressure(now(), d.pressure.doubleValue * 10.0);	/* kPa */
				}];
			break;
		case Smotion:
			if(motionmgr == nil){
				motionmgr = [[CMMotionManager alloc] init];
				motionq = [[NSOperationQueue alloc] init];
				motionq.maxConcurrentOperationCount = 1;
			}
			motionmgr.deviceMotionUpdateInterval = 1.0/50;
			[motionmgr startDeviceMotionUpdatesToQueue:motionq withHandler:^(CMDeviceMotion *m, NSError *e){
				if(m == nil)
					return;
				/* g to m/s², gravity included as an accelerometer gives it */
				double g = 9.80665;
				sensorbridge_post_motion(now(),
					(m.userAcceleration.x + m.gravity.x) * g,
					(m.userAcceleration.y + m.gravity.y) * g,
					(m.userAcceleration.z + m.gravity.z) * g,
					m.rotationRate.x, m.rotationRate.y, m.rotationRate.z);
			}];
			break;
		}
	});
	return 0;
}

void
sensorbridge_stop(int s)
{
	dispatch_async(dispatch_get_main_queue(), ^{
		switch(s){
		case Sheading:
			[headingmgr stopUpdatingHeading];
			break;
		case Spressure:
			[altimeter stopRelativeAltitudeUpdates];
			break;
		case Smotion:
			[motionmgr stopDeviceMotionUpdates];
			break;
		}
	});
}

int
sensorbridge_power(char *buf, int n)
{
	int i, m;

	dispatch_async(dispatch_get_main_queue(), ^{ refreshpower(); });
	for(i = 0; i < 20 && !havepower; i++)
		usleep(50000);
	[powerlock lock];
	if(!havepower){
		[powerlock unlock];
		return -1;
	}
	m = snprintf(buf, n, "%s", powerline);
	[powerlock unlock];
	return m < n ? m : n - 1;
}
