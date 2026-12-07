//! Public libdispatch pressure transitions, not an invented free-RAM threshold.
use std::{
    ffi::c_void,
    sync::{
        Arc,
        atomic::{AtomicU8, Ordering},
    },
};
type Obj = *mut c_void;
unsafe extern "C" {
    static _dispatch_source_type_memorypressure: u8;
    fn dispatch_get_global_queue(identifier: isize, flags: usize) -> Obj;
    fn dispatch_source_create(kind: *const c_void, handle: usize, mask: usize, queue: Obj) -> Obj;
    fn dispatch_set_context(object: Obj, context: Obj);
    fn dispatch_source_set_event_handler_f(source: Obj, handler: unsafe extern "C" fn(Obj));
    fn dispatch_source_set_cancel_handler_f(source: Obj, handler: unsafe extern "C" fn(Obj));
    fn dispatch_source_get_data(source: Obj) -> usize;
    fn dispatch_resume(object: Obj);
    fn dispatch_source_cancel(source: Obj);
    fn dispatch_release(object: Obj);
}
struct Context {
    source: Obj,
    level: Arc<AtomicU8>,
}
pub(super) struct Pressure {
    source: Obj,
    level: Arc<AtomicU8>,
}
unsafe extern "C" fn event(context: Obj) {
    // SAFETY: context belongs to this resumed source until its cancel handler.
    let context = unsafe { &*context.cast::<Context>() };
    let flags = unsafe { dispatch_source_get_data(context.source) };
    let level = if flags & 4 != 0 {
        3
    } else if flags & 2 != 0 {
        2
    } else if flags & 1 != 0 {
        1
    } else {
        return;
    };
    context.level.store(level, Ordering::Relaxed);
}
unsafe extern "C" fn cancelled(context: Obj) {
    // SAFETY: libdispatch calls this once, after all event handlers finish.
    drop(unsafe { Box::from_raw(context.cast::<Context>()) });
}
impl Pressure {
    pub fn new() -> Option<Self> {
        let level = Arc::new(AtomicU8::new(0));
        // SAFETY: public dispatch source/queue API, mask only documented levels.
        let source = unsafe {
            dispatch_source_create(
                (&raw const _dispatch_source_type_memorypressure).cast(),
                0,
                7,
                dispatch_get_global_queue(9, 0),
            )
        };
        if source.is_null() {
            return None;
        }
        let context = Box::into_raw(Box::new(Context {
            source,
            level: level.clone(),
        }));
        unsafe {
            dispatch_set_context(source, context.cast());
            dispatch_source_set_event_handler_f(source, event);
            dispatch_source_set_cancel_handler_f(source, cancelled);
            dispatch_resume(source);
        }
        Some(Self { source, level })
    }
    pub fn level(&self) -> Option<String> {
        match self.level.load(Ordering::Relaxed) {
            1 => Some("normal".into()),
            2 => Some("warning".into()),
            3 => Some("critical".into()),
            _ => None,
        }
    }
}
impl Drop for Pressure {
    fn drop(&mut self) {
        unsafe {
            dispatch_source_cancel(self.source);
            dispatch_release(self.source);
        }
    }
}
