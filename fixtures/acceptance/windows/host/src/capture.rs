use super::{Result, WindowIdentity, matches_window, require};
use std::{
    fs::File,
    io::BufWriter,
    path::Path,
    ptr::{null_mut, write_bytes},
};
use windows_sys::Win32::{
    Foundation::{HWND, INVALID_HANDLE_VALUE, RECT},
    Graphics::Gdi::{
        BI_RGB, BITMAPINFO, BITMAPINFOHEADER, BitBlt, CreateCompatibleDC, CreateDIBSection,
        DIB_RGB_COLORS, DeleteDC, DeleteObject, GdiFlush, GetDC, HBITMAP, HDC, HGDIOBJ, ReleaseDC,
        SRCCOPY, SelectObject,
    },
    Storage::Xps::PrintWindow,
    UI::{
        HiDpi::{
            DPI_AWARENESS_CONTEXT, DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2,
            SetThreadDpiAwarenessContext,
        },
        WindowsAndMessaging::{
            GetSystemMetrics, GetWindowRect, SM_CXVIRTUALSCREEN, SM_CYVIRTUALSCREEN,
            SM_XVIRTUALSCREEN, SM_YVIRTUALSCREEN,
        },
    },
};

const MAXIMUM_PIXELS: i32 = 16 * 1024 * 1024;

pub(super) fn window(identity: WindowIdentity, path: &Path) -> Result<()> {
    let _dpi = DpiScope::enter()?;
    let hwnd = usize::try_from(identity.handle)? as HWND;
    require(
        matches_window(identity),
        "Owned capture window identity changed",
    )?;
    let mut rect = RECT::default();
    require(
        unsafe { GetWindowRect(hwnd, &mut rect) } != 0,
        "Cannot measure the owned input target",
    )?;
    let width = rect
        .right
        .checked_sub(rect.left)
        .ok_or("Invalid capture width")?;
    let height = rect
        .bottom
        .checked_sub(rect.top)
        .ok_or("Invalid capture height")?;
    capture(path, width, height, |_, destination| {
        require(
            matches_window(identity),
            "Owned capture window identity changed",
        )?;
        require(
            unsafe { PrintWindow(hwnd, destination, 0) } != 0,
            "Owned input target capture failed",
        )?;
        require(
            matches_window(identity),
            "Owned capture window identity changed",
        )
    })
}

/// Called for failure diagnostics only when the runner owns the guest desktop.
pub(super) fn desktop(path: &Path) -> Result<()> {
    let _dpi = DpiScope::enter()?;
    let (left, top, width, height) = unsafe {
        (
            GetSystemMetrics(SM_XVIRTUALSCREEN),
            GetSystemMetrics(SM_YVIRTUALSCREEN),
            GetSystemMetrics(SM_CXVIRTUALSCREEN),
            GetSystemMetrics(SM_CYVIRTUALSCREEN),
        )
    };
    capture(path, width, height, |source, destination| {
        require(
            unsafe { BitBlt(destination, 0, 0, width, height, source, left, top, SRCCOPY) } != 0,
            "Owned desktop capture failed",
        )
    })
}

fn capture(
    path: &Path,
    width: i32,
    height: i32,
    draw: impl FnOnce(HDC, HDC) -> Result<()>,
) -> Result<()> {
    require(width > 0 && height > 0, "Invalid capture dimensions")?;
    let pixel_count = width
        .checked_mul(height)
        .filter(|&pixels| pixels <= MAXIMUM_PIXELS)
        .ok_or("Capture exceeds the pixel limit")?;
    let byte_count = usize::try_from(pixel_count)? * 4;
    let (surface, bits) = Surface::new(width, height, byte_count)?;
    draw(surface.source, surface.destination)?;
    require(
        unsafe { GdiFlush() } != 0,
        "Could not synchronize capture bitmap",
    )?;
    // The live DIB owns byte_count initialized bytes, with four bytes per pixel
    // and a stride of width * 4. GDI has finished drawing before this access.
    let pixels = unsafe { std::slice::from_raw_parts_mut(bits, byte_count) };
    for pixel in pixels.as_chunks_mut::<4>().0 {
        pixel.swap(0, 2);
        pixel[3] = 255;
    }
    let mut encoder = png::Encoder::new(
        BufWriter::new(File::create_new(path)?),
        u32::try_from(width)?,
        u32::try_from(height)?,
    );
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    let mut writer = encoder.write_header()?;
    writer.write_image_data(pixels)?;
    writer.finish()?;
    Ok(())
}

struct DpiScope(DPI_AWARENESS_CONTEXT);

impl DpiScope {
    fn enter() -> Result<Self> {
        let previous =
            unsafe { SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) };
        require(!previous.is_null(), "Cannot scope capture DPI")?;
        Ok(Self(previous))
    }
}

impl Drop for DpiScope {
    fn drop(&mut self) {
        unsafe { SetThreadDpiAwarenessContext(self.0) };
    }
}

struct Surface {
    source: HDC,
    destination: HDC,
    bitmap: HBITMAP,
    previous: HGDIOBJ,
}

impl Surface {
    fn new(width: i32, height: i32, byte_count: usize) -> Result<(Self, *mut u8)> {
        let mut surface = Self {
            source: unsafe { GetDC(null_mut()) },
            destination: null_mut(),
            bitmap: null_mut(),
            previous: null_mut(),
        };
        require(
            !surface.source.is_null(),
            "Cannot open a screen drawing context",
        )?;
        surface.destination = unsafe { CreateCompatibleDC(surface.source) };
        require(
            !surface.destination.is_null(),
            "Cannot allocate a capture drawing context",
        )?;
        let info = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: u32::try_from(size_of::<BITMAPINFOHEADER>())?,
                biWidth: width,
                biHeight: -height,
                biPlanes: 1,
                biBitCount: 32,
                biCompression: BI_RGB,
                ..Default::default()
            },
            ..Default::default()
        };
        let mut bits = null_mut();
        surface.bitmap = unsafe {
            CreateDIBSection(
                surface.source,
                &info,
                DIB_RGB_COLORS,
                &mut bits,
                null_mut(),
                0,
            )
        };
        require(
            !surface.bitmap.is_null() && !bits.is_null(),
            "Cannot allocate a capture bitmap",
        )?;
        let bits = bits.cast::<u8>();
        // Initialize even those pixels the window chooses not to paint.
        unsafe { write_bytes(bits, 0, byte_count) };
        let previous = unsafe { SelectObject(surface.destination, surface.bitmap) };
        require(
            !previous.is_null() && previous != INVALID_HANDLE_VALUE,
            "Cannot select the capture bitmap",
        )?;
        surface.previous = previous;
        Ok((surface, bits))
    }
}

impl Drop for Surface {
    fn drop(&mut self) {
        unsafe {
            if !self.previous.is_null() {
                SelectObject(self.destination, self.previous);
            }
            if !self.destination.is_null() {
                DeleteDC(self.destination);
            }
            if !self.bitmap.is_null() {
                DeleteObject(self.bitmap);
            }
            if !self.source.is_null() {
                ReleaseDC(null_mut(), self.source);
            }
        }
    }
}
