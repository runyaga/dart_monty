use std::{
    alloc::{GlobalAlloc, Layout, System},
    cell::Cell,
    ptr,
};

thread_local! {
    static MOUNT: Cell<bool> = const { Cell::new(false) };
}

pub(crate) struct MountScope(bool);

impl MountScope {
    pub(crate) fn enter() -> Self {
        Self(MOUNT.with(|mount| mount.replace(true)))
    }
}

impl Drop for MountScope {
    fn drop(&mut self) {
        MOUNT.with(|mount| mount.set(self.0));
    }
}

pub(crate) struct Allocator;

fn tagged(layout: Layout) -> Option<(Layout, usize)> {
    Layout::new::<bool>().extend(layout).ok()
}

fn backing(mount: bool) -> &'static dyn GlobalAlloc {
    if mount { &System } else { &monty_alloc::LimitedAllocator }
}

// SAFETY: each allocation retains its backing allocator and aligned layout until release.
unsafe impl GlobalAlloc for Allocator {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        let Some((tagged, offset)) = tagged(layout) else {
            return ptr::null_mut();
        };
        let mount = MOUNT.with(Cell::get);
        // SAFETY: the extended layout reserves the tag and the aligned caller payload.
        unsafe {
            let base = backing(mount).alloc(tagged);
            if base.is_null() {
                return base;
            }
            base.cast::<bool>().write(mount);
            base.add(offset)
        }
    }

    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        let Some((tagged, offset)) = tagged(layout) else {
            return ptr::null_mut();
        };
        let mount = MOUNT.with(Cell::get);
        // SAFETY: the extended layout reserves the tag and the aligned zeroed payload.
        unsafe {
            let base = backing(mount).alloc_zeroed(tagged);
            if base.is_null() {
                return base;
            }
            base.cast::<bool>().write(mount);
            base.add(offset)
        }
    }

    unsafe fn dealloc(&self, pointer: *mut u8, layout: Layout) {
        let (tagged, offset) = tagged(layout).unwrap();
        // SAFETY: the caller returns a live payload with its original layout and tag.
        unsafe {
            let base = pointer.sub(offset);
            backing(base.cast::<bool>().read()).dealloc(base, tagged);
        }
    }

    unsafe fn realloc(&self, pointer: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        let (old, offset) = tagged(layout).unwrap();
        let Ok(payload) = Layout::from_size_align(size, layout.align()) else {
            return ptr::null_mut();
        };
        let Some((new, _)) = tagged(payload) else {
            return ptr::null_mut();
        };
        // SAFETY: alignment and tag offset stay fixed and the backing allocator owns the block.
        unsafe {
            let base = pointer.sub(offset);
            let resized = backing(base.cast::<bool>().read()).realloc(base, old, new.size());
            if resized.is_null() {
                resized
            } else {
                resized.add(offset)
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{slice, thread};

    #[test]
    fn aligned_buffers_keep_ownership_across_scopes_and_threads() {
        for mount in [false, true] {
            for align in [1, 8, 64, 4096] {
                let scope = mount.then(MountScope::enter);
                let layout = Layout::from_size_align(97, align).unwrap();
                // SAFETY: the buffer keeps its layout through resize and cross-thread release.
                let address = unsafe {
                    let buffer = Allocator.alloc_zeroed(layout);
                    assert!(!buffer.is_null());
                    assert_eq!(buffer as usize % align, 0);
                    assert_eq!(slice::from_raw_parts(buffer, 97), &[0; 97]);
                    buffer.write_bytes(42, 97);
                    drop(scope);
                    let opposite = (!mount).then(MountScope::enter);
                    let buffer = Allocator.realloc(buffer, layout, 257);
                    assert!(!buffer.is_null());
                    assert_eq!(buffer as usize % align, 0);
                    assert_eq!(slice::from_raw_parts(buffer, 97), &[42; 97]);
                    drop(opposite);
                    buffer as usize
                };
                thread::spawn(move || {
                    let _scope = MountScope::enter();
                    // SAFETY: the thread owns this resized allocation and releases it once.
                    unsafe { Allocator.dealloc(address as *mut u8, Layout::from_size_align(257, align).unwrap()) };
                })
                .join()
                .unwrap();
            }
        }
    }
}
