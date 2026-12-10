#include <windows.h>
#include <commctrl.h>
#include <shellapi.h>

extern void paperCloseRequested(void);

static LRESULT CALLBACK on_message(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, UINT_PTR id, DWORD_PTR data) {
    if (msg == WM_CLOSE) {   // the page saves, then the shell quits
        paperCloseRequested();
        return 0;
    }
    return DefSubclassProc(hwnd, msg, wp, lp);
}

void paper_setup(void *hwnd) {
    SetWindowSubclass((HWND)hwnd, on_message, 1, 0);
}

int paper_trash(const unsigned short *path) {
    SHFILEOPSTRUCTW op = {0};
    op.wFunc = FO_DELETE;
    op.pFrom = (LPCWSTR)path;
    op.fFlags = FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_SILENT | FOF_NOERRORUI;
    return SHFileOperationW(&op) != 0 || op.fAnyOperationsAborted;
}

void paper_alert(const unsigned short *msg) {
    MessageBoxW(NULL, (LPCWSTR)msg, L"Paper", MB_OK | MB_ICONERROR);
}
