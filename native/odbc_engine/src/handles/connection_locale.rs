use crate::error::{OdbcError, Result};
use std::io;
use std::ptr;

/// ANSI-only drivers such as SQLite receive UTF-8 via unixODBC's wide bridge.
/// The raw locale handles keep this guard on the thread that installed it.
pub(super) struct ThreadLocale {
    previous: libc::locale_t,
    active: libc::locale_t,
}

impl ThreadLocale {
    pub(super) fn utf8() -> Result<Self> {
        // SAFETY: null queries the thread locale. Only its private duplicate
        // is modified. Successful newlocale consumes that duplicate.
        unsafe {
            let previous = libc::uselocale(ptr::null_mut());
            if previous.is_null() {
                return Err(locale_error("read"));
            }
            let base = libc::duplocale(previous);
            if base.is_null() {
                return Err(locale_error("duplicate"));
            }
            let active = libc::newlocale(libc::LC_CTYPE_MASK, c"C.UTF-8".as_ptr(), base);
            if active.is_null() {
                let error = locale_error("create UTF-8");
                libc::freelocale(base);
                return Err(error);
            }
            if libc::uselocale(active).is_null() {
                let error = locale_error("activate UTF-8");
                libc::freelocale(active);
                return Err(error);
            }
            Ok(Self { previous, active })
        }
    }
}

impl Drop for ThreadLocale {
    fn drop(&mut self) {
        // SAFETY: previous belongs to the caller and remains valid throughout
        // the synchronous connect. Never free a locale still used by the thread.
        unsafe {
            if libc::uselocale(self.previous).is_null() {
                log::error!("{}", locale_error("restore"));
            } else {
                libc::freelocale(self.active);
            }
        }
    }
}

fn locale_error(action: &str) -> OdbcError {
    OdbcError::InternalError(format!(
        "Cannot {action} ODBC thread locale: {}",
        io::Error::last_os_error()
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn should_restore_callers_locale_when_connection_scope_ends() {
        // SAFETY: null only queries the current thread's locale.
        let current = || unsafe { libc::uselocale(ptr::null_mut()) };
        let original = current();
        {
            let _outer = ThreadLocale::utf8().expect("outer connection scope");
            let outer = current();
            assert_ne!(outer, original);
            {
                let _inner = ThreadLocale::utf8().expect("nested connection scope");
                // SAFETY: nl_langinfo returns a borrowed NUL-terminated string
                // read immediately while the thread locale is unchanged.
                let codeset = unsafe { std::ffi::CStr::from_ptr(libc::nl_langinfo(libc::CODESET)) };
                assert_eq!(codeset, c"UTF-8");
            }
            assert_eq!(current(), outer);
        }
        assert_eq!(current(), original);
    }
}
