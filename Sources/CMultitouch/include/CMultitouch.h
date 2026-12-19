// Declarations for the private MultitouchSupport.framework. None of this is
// documented by Apple; the layout below is the long-standing reverse-engineered
// one and may change between macOS releases.
#ifndef CMULTITOUCH_H
#define CMULTITOUCH_H

#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>

typedef struct {
    float x;
    float y;
} MTPoint;

typedef struct {
    MTPoint position;
    MTPoint velocity;
} MTVector;

// Path stages reported in MTTouch.state.
enum {
    MTTouchStateNotTracking = 0,
    MTTouchStateStartInRange = 1,
    MTTouchStateHoverInRange = 2,
    MTTouchStateMakeTouch = 3,
    MTTouchStateTouching = 4,
    MTTouchStateBreakTouch = 5,
    MTTouchStateLingerInRange = 6,
    MTTouchStateOutOfRange = 7,
};

typedef struct {
    int32_t frame;
    double timestamp;
    int32_t identifier;
    int32_t state;
    int32_t fingerID;
    int32_t handID;
    MTVector normalized; // position is 0...1 across the trackpad, origin bottom-left
    float size;
    int32_t zero1;
    float angle;
    float majorAxis;
    float minorAxis;
    MTVector absolute;
    int32_t zero2[2];
    float density;
} MTTouch;

typedef void *MTDeviceRef;
typedef int (*MTContactCallbackFunction)(MTDeviceRef device, MTTouch *touches, int touchCount,
                                         double timestamp, int frame);

CFMutableArrayRef MTDeviceCreateList(void);
void MTRegisterContactFrameCallback(MTDeviceRef device, MTContactCallbackFunction callback);
void MTUnregisterContactFrameCallback(MTDeviceRef device, MTContactCallbackFunction callback);
int MTDeviceStart(MTDeviceRef device, int mode);
int MTDeviceStop(MTDeviceRef device);
OSStatus MTDeviceGetDeviceID(MTDeviceRef device, uint64_t *deviceID);
// The touch surface's size, in hundredths of a millimetre.
OSStatus MTDeviceGetSensorSurfaceDimensions(MTDeviceRef device, int32_t *width, int32_t *height);

// The trackpad's haptic actuator, found by the device ID above. `actuationID` picks a
// waveform, measured by touch with `--haptic-test`: 1 is the lightest. The three trailing
// arguments are not understood and are passed as zero.
typedef CFTypeRef MTActuatorRef;
MTActuatorRef MTActuatorCreateFromDeviceID(uint64_t deviceID);
OSStatus MTActuatorOpen(MTActuatorRef actuator);
OSStatus MTActuatorClose(MTActuatorRef actuator);
bool MTActuatorIsOpen(MTActuatorRef actuator);
OSStatus MTActuatorActuate(MTActuatorRef actuator, int32_t actuationID, uint32_t unknown1, float unknown2,
                           float unknown3);

#endif
