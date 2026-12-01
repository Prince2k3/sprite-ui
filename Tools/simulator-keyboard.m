// Test-only Xcode 27 simulator HID interop. Never linked into a library or app target.
// Protocol reference: https://fbidb.io/idb/fbsimulatorcontrol/
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <xpc/xpc.h>
#import <mach/mach.h>

static void fail(NSString *message) {
    fprintf(stderr, "simulator-keyboard: %s\n", (message ?: @"Unknown transport error").UTF8String);
    exit(1);
}
static id objectCall(id object, NSString *selector) {
    SEL sel = NSSelectorFromString(selector);
    if (![object respondsToSelector:sel]) fail([@"Missing selector: " stringByAppendingString:selector]);
    return ((id (*)(id, SEL))objc_msgSend)(object, sel);
}
static xpc_object_t message(uint64_t usage, uint64_t state, bool barrier) {
    xpc_object_t value = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_string(value, "messageType", "IndigoKeyboardButtonEvent");
    xpc_dictionary_set_string(value, "featureIdentifier", "com.apple.coredevice.feature.remote.hid.digitizer");
    xpc_dictionary_set_bool(value, "isBarrier", barrier);
    xpc_object_t payload = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_uint64(payload, "usageCode", usage);
    xpc_dictionary_set_uint64(payload, "state", state);
    xpc_dictionary_set_value(value, "payload", payload);
    return value;
}
static void drain(xpc_connection_t connection) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSString *failure = nil;
    xpc_connection_send_message_with_reply(connection, message(0, 2, true), dispatch_get_global_queue(0, 0), ^(xpc_object_t reply) {
        if (xpc_get_type(reply) == XPC_TYPE_ERROR) failure = @(xpc_dictionary_get_string(reply, XPC_ERROR_KEY_DESCRIPTION));
        dispatch_semaphore_signal(done);
    });
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC))) fail(@"HID reply timed out");
    if (failure) fail(failure);
}
int main(int argc, const char *argv[]) { @autoreleasepool {
    if (argc != 4) fail(@"Usage: simulator-keyboard DEVELOPER_DIR SIMULATOR_UUID HID_USAGE");
    if (![[NSUUID alloc] initWithUUIDString:@(argv[2])]) fail(@"Invalid simulator UUID");
    char *end = NULL;
    uint64_t usage = strtoull(argv[3], &end, 10);
    if (!argv[3][0] || *end || ![@[@0, @44, @81, @82] containsObject:@(usage)]) fail(@"Unsupported keyboard usage");
    if (!dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW)) fail(@(dlerror()));
    NSError *error = nil;
    Class cls = NSClassFromString(@"SimServiceContext");
    SEL selector = NSSelectorFromString(@"sharedServiceContextForDeveloperDir:error:");
    if (![cls respondsToSelector:selector]) fail(@"CoreSimulator service context unavailable");
    id context = ((id (*)(id,SEL,id,NSError **))objc_msgSend)(cls, selector, @(argv[1]), &error);
    if (!context) fail(error.description);
    selector = NSSelectorFromString(@"defaultDeviceSetWithError:");
    if (![context respondsToSelector:selector]) fail(@"CoreSimulator device-set lookup unavailable");
    id set = ((id (*)(id,SEL,NSError **))objc_msgSend)(context, selector, &error);
    if (!set) fail(error.description);
    id device = nil;
    for (id candidate in objectCall(set, @"availableDevices")) {
        if ([[objectCall(candidate, @"UDID") UUIDString] caseInsensitiveCompare:@(argv[2])] == NSOrderedSame) { device = candidate; break; }
    }
    if (!device) fail(@"Simulator UUID not found");
    if ([[device valueForKey:@"state"] integerValue] != 3) fail(@"Simulator must be booted");
    selector = NSSelectorFromString(@"lookup:error:");
    if (![device respondsToSelector:selector]) fail(@"CoreSimulator HID service lookup unavailable");
    mach_port_t port = ((mach_port_t (*)(id,SEL,id,NSError **))objc_msgSend)(device, selector, @"com.apple.coredevice.feature.remote.hid.digitizer", &error);
    if (!port) fail(error.description ?: @"HID service missing");
    xpc_object_t (*endpoint)(mach_port_t,uint64_t,uint64_t) = dlsym(RTLD_DEFAULT, "xpc_endpoint_create_mach_port_4sim");
    xpc_connection_t (*connect)(xpc_object_t) = dlsym(RTLD_DEFAULT, "xpc_connection_create_from_endpoint");
    void (*enable)(xpc_connection_t) = dlsym(RTLD_DEFAULT, "xpc_connection_enable_sim2host_4sim");
    if (!endpoint || !connect || !enable) fail(@"Simulator XPC bridge unavailable");
    xpc_connection_t connection = connect(endpoint(port, 0, 0));
    if (!connection) fail(@"HID connection missing");
    enable(connection);
    xpc_connection_set_event_handler(connection, ^(xpc_object_t event) {});
    xpc_connection_resume(connection);
    drain(connection);
    usleep(200000);
    if (!usage) { xpc_connection_cancel(connection); puts("Native HID ready"); return 0; }
    xpc_connection_send_message(connection, message(usage, 1, false));
    usleep(60000);
    xpc_connection_send_message(connection, message(usage, 2, false));
    drain(connection);
    usleep(100000);
    xpc_connection_cancel(connection);
    puts("Native HID key delivered");
} }
