#include "NativeShim.h"

#include <windows.h>
#include <shlwapi.h>
#include <wincodec.h>
#include <stdlib.h>
#include <string.h>

namespace {

template <class T> void release(T *&object) {
    if (object) object->Release();
    object = nullptr;
}

uint8_t *copyOut(const void *data, size_t size, int32_t *length) {
    if (size == 0 || size > 0x7fffffff) return nullptr;
    auto *out = static_cast<uint8_t *>(malloc(size));
    if (!out) return nullptr;
    memcpy(out, data, size);
    *length = static_cast<int32_t>(size);
    return out;
}

// a clipboard DIB has no file header; WIC's BMP decoder needs one, with the offset of the pixels after the header, the
// bit-field masks a plain header leaves outside itself, and the color table
IStream *bitmapFile(const BYTE *dib, SIZE_T size) {
    if (size < sizeof(BITMAPINFOHEADER)) return nullptr;
    const auto *header = reinterpret_cast<const BITMAPINFOHEADER *>(dib);
    DWORD colors = header->biClrUsed ? header->biClrUsed : (header->biBitCount <= 8 ? 1u << header->biBitCount : 0);
    DWORD masks = header->biSize == sizeof(BITMAPINFOHEADER) && header->biCompression == BI_BITFIELDS ? 12 : 0;
    BITMAPFILEHEADER file = {};
    file.bfType = 0x4D42;
    file.bfSize = static_cast<DWORD>(sizeof(file) + size);
    file.bfOffBits = static_cast<DWORD>(sizeof(file) + header->biSize + masks + colors * 4);
    IStream *stream = SHCreateMemStream(nullptr, 0);
    if (!stream) return nullptr;
    ULONG written = 0;
    if (FAILED(stream->Write(&file, sizeof(file), &written)) || FAILED(stream->Write(dib, static_cast<ULONG>(size), &written))) {
        release(stream);
        return nullptr;
    }
    LARGE_INTEGER start = {};
    stream->Seek(start, STREAM_SEEK_SET, nullptr);
    return stream;
}

uint8_t *pngFromDib(const BYTE *dib, SIZE_T size, int32_t *length) {
    IStream *source = bitmapFile(dib, size);
    if (!source) return nullptr;
    uint8_t *out = nullptr;
    IWICImagingFactory *factory = nullptr;
    IWICBitmapDecoder *decoder = nullptr;
    IWICBitmapFrameDecode *frame = nullptr;
    IStream *target = nullptr;
    IWICBitmapEncoder *encoder = nullptr;
    IWICBitmapFrameEncode *page = nullptr;
    HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    if (SUCCEEDED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory))) &&
        SUCCEEDED(factory->CreateDecoderFromStream(source, nullptr, WICDecodeMetadataCacheOnDemand, &decoder)) &&
        SUCCEEDED(decoder->GetFrame(0, &frame)) && (target = SHCreateMemStream(nullptr, 0)) != nullptr &&
        SUCCEEDED(factory->CreateEncoder(GUID_ContainerFormatPng, nullptr, &encoder)) &&
        SUCCEEDED(encoder->Initialize(target, WICBitmapEncoderNoCache)) && SUCCEEDED(encoder->CreateNewFrame(&page, nullptr)) &&
        SUCCEEDED(page->Initialize(nullptr)) && SUCCEEDED(page->WriteSource(frame, nullptr)) && SUCCEEDED(page->Commit()) &&
        SUCCEEDED(encoder->Commit())) {
        STATSTG stat = {};
        LARGE_INTEGER start = {};
        if (SUCCEEDED(target->Stat(&stat, STATFLAG_NONAME)) && stat.cbSize.QuadPart > 0 && stat.cbSize.QuadPart < 0x7fffffff &&
            SUCCEEDED(target->Seek(start, STREAM_SEEK_SET, nullptr))) {
            auto size = static_cast<ULONG>(stat.cbSize.QuadPart);
            out = static_cast<uint8_t *>(malloc(size));
            ULONG read = 0;
            if (out && SUCCEEDED(target->Read(out, size, &read)) && read == size) {
                *length = static_cast<int32_t>(size);
            } else {
                free(out);
                out = nullptr;
            }
        }
    }
    release(page);
    release(encoder);
    release(target);
    release(frame);
    release(decoder);
    release(factory);
    release(source);
    if (SUCCEEDED(com)) CoUninitialize();
    return out;
}

} // namespace

extern "C" uint8_t *nt_clipboard_png(int32_t *length) {
    *length = 0;
    // an app copying an image with transparency also offers it as a registered "PNG" format, which keeps the alpha a DIB loses
    UINT png = RegisterClipboardFormatW(L"PNG");
    if (HANDLE handle = GetClipboardData(png)) {
        if (const void *data = GlobalLock(handle)) {
            uint8_t *out = copyOut(data, GlobalSize(handle), length);
            GlobalUnlock(handle);
            if (out) return out;
        }
    }
    for (UINT format : {static_cast<UINT>(CF_DIBV5), static_cast<UINT>(CF_DIB)}) {
        HANDLE handle = GetClipboardData(format);
        if (!handle) continue;
        const auto *dib = static_cast<const BYTE *>(GlobalLock(handle));
        if (!dib) continue;
        uint8_t *out = pngFromDib(dib, GlobalSize(handle), length);
        GlobalUnlock(handle);
        if (out) return out;
    }
    return nullptr;
}

extern "C" void nt_free_bytes(uint8_t *bytes) { free(bytes); }
