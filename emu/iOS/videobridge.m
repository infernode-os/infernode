/*
 * videobridge — iOS: AVFoundation, for devvideo (#Λ, video(3);
 * videobridge.h).
 *
 * A capture session on the back or front wide camera at the preset
 * nearest the size asked (the size start reports is the preset's), its
 * frames delivered as NV12 on a serial queue of its own and repacked
 * as I420.  The first start asks for the camera's permission if it has
 * not been asked; the session begins once it is given.  A permission
 * refused is a refusal of the open, saying so.
 */

#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#include <dispatch/dispatch.h>
#include <stdlib.h>
#include "videobridge.h"

@interface InfernodeVideoDelegate : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate>
@property (atomic, assign) int w, h;
@end

static AVCaptureSession *session;		/* sessionq only */
static InfernodeVideoDelegate *vdelegate;
static dispatch_queue_t sessionq, frameq;
static unsigned char *i420;			/* frameq only */
static int i420size;

@implementation InfernodeVideoDelegate
- (void)captureOutput:(AVCaptureOutput *)o didOutputSampleBuffer:(CMSampleBufferRef)sb
	fromConnection:(AVCaptureConnection *)c
{
	CVPixelBufferRef pb = CMSampleBufferGetImageBuffer(sb);
	int w, h, x, y, n;
	const unsigned char *yp, *uvp;
	size_t ys, uvs;
	unsigned char *u, *v;

	if(pb == NULL || CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess)
		return;
	w = (int)CVPixelBufferGetWidthOfPlane(pb, 0) & ~1;
	h = (int)CVPixelBufferGetHeightOfPlane(pb, 0) & ~1;
	n = w*h + 2*(w/2)*(h/2);
	if(w != self.w || h != self.h || CVPixelBufferGetPlaneCount(pb) < 2){
		CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
		return;
	}
	if(i420size < n){
		free(i420);
		i420 = malloc(n);
		i420size = i420 != NULL ? n : 0;
		if(i420 == NULL){
			CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
			return;
		}
	}
	yp = CVPixelBufferGetBaseAddressOfPlane(pb, 0);
	ys = CVPixelBufferGetBytesPerRowOfPlane(pb, 0);
	uvp = CVPixelBufferGetBaseAddressOfPlane(pb, 1);
	uvs = CVPixelBufferGetBytesPerRowOfPlane(pb, 1);
	for(y = 0; y < h; y++)
		memcpy(i420 + y*w, yp + y*ys, w);
	u = i420 + w*h;
	v = u + (w/2)*(h/2);
	for(y = 0; y < h/2; y++){
		const unsigned char *r = uvp + y*uvs;
		for(x = 0; x < w/2; x++){
			u[y*(w/2) + x] = r[2*x];
			v[y*(w/2) + x] = r[2*x + 1];
		}
	}
	CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
	videobridge_post_frame(i420, w, h);
}
@end

/* the presets, smallest first, and their sizes (landscape) */
static struct { NSString *__unsafe_unretained *p; int w, h; } presets[] = {
	{ &AVCaptureSessionPreset352x288, 352, 288 },
	{ &AVCaptureSessionPreset640x480, 640, 480 },
	{ &AVCaptureSessionPreset1280x720, 1280, 720 },
	{ &AVCaptureSessionPreset1920x1080, 1920, 1080 },
	{ &AVCaptureSessionPreset3840x2160, 3840, 2160 },
};

static int
nearest(int w, int h)
{
	int i, best, d, bd;

	best = 1;
	bd = 1<<30;
	for(i = 0; i < (int)(sizeof presets / sizeof presets[0]); i++){
		d = abs(presets[i].w - w) + abs(presets[i].h - h);
		if(d < bd){
			bd = d;
			best = i;
		}
	}
	return best;
}

static void
begin(int camera, int pi, int fps)
{
	AVCaptureDevice *dev;
	AVCaptureDeviceInput *in;
	AVCaptureVideoDataOutput *out;
	NSError *e = nil;

	dev = [AVCaptureDevice defaultDeviceWithDeviceType:AVCaptureDeviceTypeBuiltInWideAngleCamera
		mediaType:AVMediaTypeVideo
		position:camera ? AVCaptureDevicePositionFront : AVCaptureDevicePositionBack];
	if(dev == nil){
		fprintf(stderr, "video: no %s camera\n", camera ? "front" : "back");
		return;
	}
	in = [AVCaptureDeviceInput deviceInputWithDevice:dev error:&e];
	if(in == nil){
		fprintf(stderr, "video: %s\n", e.localizedDescription.UTF8String);
		return;
	}
	session = [[AVCaptureSession alloc] init];
	[session beginConfiguration];
	if([session canSetSessionPreset:*presets[pi].p])
		session.sessionPreset = *presets[pi].p;
	if([session canAddInput:in])
		[session addInput:in];
	out = [[AVCaptureVideoDataOutput alloc] init];
	out.videoSettings = @{ (id)kCVPixelBufferPixelFormatTypeKey:
		@(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) };
	out.alwaysDiscardsLateVideoFrames = YES;
	[out setSampleBufferDelegate:vdelegate queue:frameq];
	if([session canAddOutput:out])
		[session addOutput:out];
	[session commitConfiguration];
	/* the rate, where the camera's format allows it */
	if([dev lockForConfiguration:&e]){
		for(AVFrameRateRange *r in dev.activeFormat.videoSupportedFrameRateRanges)
			if(fps >= r.minFrameRate && fps <= r.maxFrameRate){
				dev.activeVideoMinFrameDuration = CMTimeMake(1, fps);
				dev.activeVideoMaxFrameDuration = CMTimeMake(1, fps);
				break;
			}
		[dev unlockForConfiguration];
	}
	[session startRunning];
}

void
videobridge_init(void)
{
	sessionq = dispatch_queue_create("infernode.video.session", DISPATCH_QUEUE_SERIAL);
	frameq = dispatch_queue_create("infernode.video.frames", DISPATCH_QUEUE_SERIAL);
	vdelegate = [[InfernodeVideoDelegate alloc] init];
}

int
videobridge_start(int camera, int *w, int *h, int fps, char *err, int errlen)
{
	int pi;

	switch([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo]){
	case AVAuthorizationStatusDenied:
	case AVAuthorizationStatusRestricted:
		snprintf(err, errlen, "camera permission denied (Settings, InferNode, Camera)");
		return -1;
	default:
		break;
	}
	pi = nearest(*w, *h);
	*w = presets[pi].w;
	*h = presets[pi].h;
	vdelegate.w = *w;
	vdelegate.h = *h;
	dispatch_async(sessionq, ^{
		if(session != nil){
			[session stopRunning];
			session = nil;
		}
		if([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo] == AVAuthorizationStatusAuthorized){
			begin(camera, pi, fps);
			return;
		}
		[AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted){
			if(granted)
				dispatch_async(sessionq, ^{ begin(camera, pi, fps); });
			else
				fprintf(stderr, "video: camera permission denied\n");
		}];
	});
	return 0;
}

void
videobridge_stop(void)
{
	dispatch_async(sessionq, ^{
		[session stopRunning];
		session = nil;
	});
}

int
videobridge_offers(char *buf, int n)
{
	return snprintf(buf, n, "back front; 352x288 640x480 1280x720 1920x1080 3840x2160; the rates the camera's format allows");
}
