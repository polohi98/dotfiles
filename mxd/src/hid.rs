use core::ffi::{CStr, c_char, c_void};
use core::ptr;

use crate::system::{Failure, exit_for_restart};

type Ref = *const c_void;
type Unused = *const c_void;
type Status = i32;

const NUMBER_I32: isize = 3;
const UTF8: u32 = 0x0800_0100;
const OUTPUT_REPORT: u32 = 1;
const SET_REPORT_TIMEOUT_MS: u32 = 2000;
const QUEUE_DEPTH: u32 = 32;

const REPORT_ID: u8 = 0x11;
pub const REPORT_LEN: usize = 20;

#[repr(C)]
struct PlugIn {
    reserved: Unused,
    query_interface: extern "C" fn(*mut *mut PlugIn, Uuid, *mut *mut *mut Device) -> Status,
    add_ref: Unused,
    release: extern "C" fn(*mut *mut PlugIn) -> u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct Uuid([u8; 16]);

// The layout is `IOHIDDeviceInterface122` in IOKit/hid/IOHIDLibObsolete.h. The newer API has no
// queue for whole reports, and its report callback wakes the process on every pointer movement.
#[repr(C)]
struct Device {
    unknown: [Unused; 3],
    release: extern "C" fn(*mut *mut Device) -> u32,
    event_sources_and_ports: [Unused; 4],
    open: extern "C" fn(*mut *mut Device, u32) -> Status,
    close: extern "C" fn(*mut *mut Device) -> Status,
    callbacks_and_values: [Unused; 6],
    alloc_queue: extern "C" fn(*mut *mut Device) -> *mut *mut Queue,
    alloc_transaction: Unused,
    set_report: extern "C" fn(
        *mut *mut Device,
        u32,
        u32,
        *const u8,
        u32,
        u32,
        Unused,
        Unused,
        Unused,
    ) -> Status,
}

#[repr(C)]
struct Queue {
    unknown: [Unused; 3],
    release: extern "C" fn(*mut *mut Queue) -> u32,
    create_event_source: extern "C" fn(*mut *mut Queue, *mut Ref) -> Status,
    event_source_and_ports: [Unused; 3],
    create: extern "C" fn(*mut *mut Queue, u32, u32) -> Status,
    dispose: extern "C" fn(*mut *mut Queue) -> Status,
    add_element: extern "C" fn(*mut *mut Queue, u32, u32) -> Status,
    remove_and_has_element: [Unused; 2],
    start: extern "C" fn(*mut *mut Queue) -> Status,
    stop: extern "C" fn(*mut *mut Queue) -> Status,
    next_event: extern "C" fn(*mut *mut Queue, *mut Event, u64, u32) -> Status,
    set_event_callout: extern "C" fn(*mut *mut Queue, QueueCallback, *mut c_void, Unused) -> Status,
}

type QueueCallback = extern "C" fn(*mut c_void, Status, Unused, Unused);

#[repr(C)]
struct Event {
    element: [u32; 2],
    value: i32,
    timestamp: [u32; 2],
    report_len: u32,
    report: *mut u8,
}

#[link(name = "IOKit", kind = "framework")]
unsafe extern "C" {
    fn IOServiceMatching(class: *const c_char) -> Ref;
    fn IONotificationPortCreate(main_port: u32) -> Ref;
    fn IONotificationPortGetRunLoopSource(port: Ref) -> Ref;
    fn IOServiceAddMatchingNotification(
        port: Ref,
        kind: *const c_char,
        matching: Ref,
        callback: extern "C" fn(*mut c_void, u32),
        context: *mut c_void,
        iterator: *mut u32,
    ) -> Status;
    fn IOIteratorNext(iterator: u32) -> u32;
    fn IOObjectRelease(object: u32) -> Status;
    fn IORegistryEntryCreateCFProperty(entry: u32, key: Ref, allocator: Ref, options: u32) -> Ref;
    fn IOCreatePlugInInterfaceForService(
        service: u32,
        plug_in_type: Ref,
        interface_type: Ref,
        plug_in: *mut *mut *mut PlugIn,
        score: *mut i32,
    ) -> Status;
}

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    static kCFRunLoopDefaultMode: Ref;
    fn CFRunLoopGetCurrent() -> Ref;
    fn CFRunLoopRun();
    fn CFRunLoopAddSource(run_loop: Ref, source: Ref, mode: Ref);
    fn CFRunLoopSourceInvalidate(source: Ref);
    fn CFStringCreateWithCString(allocator: Ref, text: *const c_char, encoding: u32) -> Ref;
    fn CFNumberCreate(allocator: Ref, kind: isize, value: *const i32) -> Ref;
    fn CFNumberGetValue(number: Ref, kind: isize, value: *mut i32) -> bool;
    fn CFDictionarySetValue(dictionary: Ref, key: Ref, value: Ref);
    fn CFDictionaryGetValue(dictionary: Ref, key: Ref) -> Ref;
    fn CFArrayGetCount(array: Ref) -> isize;
    fn CFArrayGetValueAtIndex(array: Ref, index: isize) -> Ref;
    fn CFUUIDCreateFromUUIDBytes(allocator: Ref, bytes: Uuid) -> Ref;
    fn CFRelease(object: Ref);
}

unsafe extern "C" {
    fn free(pointer: *mut c_void);
}

struct Owned(Ref);

impl Drop for Owned {
    fn drop(&mut self) {
        unsafe { CFRelease(self.0) }
    }
}

fn string(text: &CStr) -> Owned {
    Owned(unsafe { CFStringCreateWithCString(ptr::null(), text.as_ptr(), UTF8) })
}

fn number(value: i32) -> Owned {
    Owned(unsafe { CFNumberCreate(ptr::null(), NUMBER_I32, &value) })
}

fn check(call: &'static CStr, status: Status) -> Result<(), Failure> {
    match status {
        0 => Ok(()),
        _ => Err(Failure {
            reason: call,
            code: status,
        }),
    }
}

pub trait Handler {
    fn connected(&mut self, mouse: &Mouse);
    fn report(&mut self, mouse: &Mouse, report: [u8; REPORT_LEN]);
}

pub struct Mouse {
    device: *mut *mut Device,
    queue: *mut *mut Queue,
    source: Ref,
}

impl Mouse {
    fn open(service: u32, callback: QueueCallback, context: *mut c_void) -> Result<Self, Failure> {
        let report_element = report_element(service).ok_or(Failure {
            reason: c"the mouse has no HID++ report",
            code: 0,
        })?;
        let device = device_interface(service)?;
        let (queue, mut source) = unsafe { (((**device).alloc_queue)(device), ptr::null()) };
        let mouse = unsafe {
            check(c"cannot open the mouse", ((**device).open)(device, 0))?;
            check(
                c"cannot create queue",
                ((**queue).create)(queue, 0, QUEUE_DEPTH),
            )?;
            check(
                c"cannot add element",
                ((**queue).add_element)(queue, report_element, 0),
            )?;
            check(
                c"cannot create event source",
                ((**queue).create_event_source)(queue, &mut source),
            )?;
            Self {
                device,
                queue,
                source,
            }
        };
        unsafe {
            check(
                c"cannot set event callout",
                ((**queue).set_event_callout)(queue, callback, context, ptr::null()),
            )?;
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode);
            check(c"cannot start queue", ((**queue).start)(queue))?;
        }
        Ok(mouse)
    }

    pub fn send(&self, message: [u8; REPORT_LEN - 1]) -> Result<(), Failure> {
        let mut report = [REPORT_ID; REPORT_LEN];
        report[1..].copy_from_slice(&message);
        let status = unsafe {
            ((**self.device).set_report)(
                self.device,
                OUTPUT_REPORT,
                REPORT_ID.into(),
                report.as_ptr(),
                REPORT_LEN as u32,
                SET_REPORT_TIMEOUT_MS,
                ptr::null(),
                ptr::null(),
                ptr::null(),
            )
        };
        check(c"cannot send to the mouse", status)
    }

    pub fn next_report(&self) -> Option<[u8; REPORT_LEN]> {
        let mut event = Event {
            element: [0; 2],
            value: 0,
            timestamp: [0; 2],
            report_len: 0,
            report: ptr::null_mut(),
        };
        unsafe {
            if ((**self.queue).next_event)(self.queue, &mut event, 0, 0) != 0 {
                return None;
            }
            let mut report = [0; REPORT_LEN];
            let len = REPORT_LEN.min(event.report_len as usize);
            ptr::copy_nonoverlapping(event.report, report.as_mut_ptr(), len);
            free(event.report.cast());
            Some(report)
        }
    }
}

impl Drop for Mouse {
    fn drop(&mut self) {
        unsafe {
            CFRunLoopSourceInvalidate(self.source);
            ((**self.queue).stop)(self.queue);
            ((**self.queue).dispose)(self.queue);
            ((**self.queue).release)(self.queue);
            ((**self.device).close)(self.device);
            ((**self.device).release)(self.device);
        }
    }
}

fn report_element(service: u32) -> Option<u32> {
    let property = |dictionary, key: &CStr| unsafe {
        let mut value = 0;
        let number = CFDictionaryGetValue(dictionary, string(key).0);
        (!number.is_null() && CFNumberGetValue(number, NUMBER_I32, &mut value)).then_some(value)
    };
    unsafe {
        let key = string(c"InputReportElements");
        let elements = IORegistryEntryCreateCFProperty(service, key.0, ptr::null(), 0);
        if elements.is_null() {
            return None;
        }
        let elements = Owned(elements);
        (0..CFArrayGetCount(elements.0))
            .map(|index| CFArrayGetValueAtIndex(elements.0, index))
            .find(|&element| property(element, c"ReportID") == Some(REPORT_ID.into()))
            .and_then(|element| property(element, c"ElementCookie"))
            .map(|cookie| cookie as u32)
    }
}

fn device_interface(service: u32) -> Result<*mut *mut Device, Failure> {
    const HID_USER_CLIENT: Uuid = uuid(0xfa12fa38_6f1a_11d4_ba0c_0005028f18d5);
    const CF_PLUG_IN: Uuid = uuid(0xc244e858_109c_11d4_91d4_0050e4c6426f);
    const DEVICE_INTERFACE_122: Uuid = uuid(0xb70abf31_16d5_11d7_ab35_000393992e38);

    let (mut plug_in, mut device, mut score) = (ptr::null_mut(), ptr::null_mut(), 0);
    unsafe {
        let client_type = Owned(CFUUIDCreateFromUUIDBytes(ptr::null(), HID_USER_CLIENT));
        let plug_in_type = Owned(CFUUIDCreateFromUUIDBytes(ptr::null(), CF_PLUG_IN));
        let status = IOCreatePlugInInterfaceForService(
            service,
            client_type.0,
            plug_in_type.0,
            &mut plug_in,
            &mut score,
        );
        check(c"cannot create plug-in", status)?;
        let status = ((**plug_in).query_interface)(plug_in, DEVICE_INTERFACE_122, &mut device);
        ((**plug_in).release)(plug_in);
        check(c"cannot query interface", status)?;
    }
    Ok(device)
}

const fn uuid(value: u128) -> Uuid {
    Uuid(value.to_be_bytes())
}

struct Context<H> {
    handler: H,
    mouse: Option<Mouse>,
}

pub fn run(vendor_id: i32, product_id: i32, handler: impl Handler) -> Result<(), Failure> {
    let mut context = Context {
        handler,
        mouse: None,
    };
    start(vendor_id, product_id, &raw mut context)?;
    unsafe { CFRunLoopRun() };
    Ok(())
}

fn start<H: Handler>(vendor: i32, product: i32, context: *mut Context<H>) -> Result<(), Failure> {
    let mut iterator = 0;
    unsafe {
        let matching = IOServiceMatching(c"IOHIDDevice".as_ptr());
        CFDictionarySetValue(matching, string(c"VendorID").0, number(vendor).0);
        CFDictionarySetValue(matching, string(c"ProductID").0, number(product).0);
        let port = IONotificationPortCreate(0);
        let source = IONotificationPortGetRunLoopSource(port);
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode);
        let status = IOServiceAddMatchingNotification(
            port,
            c"IOServiceMatched".as_ptr(),
            matching,
            on_match::<H>,
            context.cast(),
            &mut iterator,
        );
        check(c"cannot watch for the mouse", status)?;
    }
    on_match::<H>(context.cast(), iterator);
    Ok(())
}

extern "C" fn on_match<H: Handler>(raw_context: *mut c_void, iterator: u32) {
    let context = unsafe { &mut *raw_context.cast::<Context<H>>() };
    loop {
        let service = unsafe { IOIteratorNext(iterator) };
        if service == 0 {
            return;
        }
        let mouse = Mouse::open(service, on_report::<H>, raw_context);
        unsafe { IOObjectRelease(service) };
        match mouse {
            Ok(mouse) => context.handler.connected(context.mouse.insert(mouse)),
            Err(error) => exit_for_restart(error),
        }
    }
}

extern "C" fn on_report<H: Handler>(context: *mut c_void, _: Status, _: Unused, _: Unused) {
    let context = unsafe { &mut *context.cast::<Context<H>>() };
    let Some(mouse) = &context.mouse else { return };
    while let Some(report) = mouse.next_report() {
        context.handler.report(mouse, report);
    }
}
