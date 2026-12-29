// Called off the render thread. Index 0..25 is A:..Z:. 1 = present,
// 0 = unavailable/non-local, -1 = invalid call or incomplete inventory.
// Output: UTF-8 GUID and label (both NUL terminated), total and available
// bytes for this caller. The letter is not part of the stable identity.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>
#include <limits.h>

int32_t pc_storage_volume(uint32_t index, uint8_t *guid, uint64_t guid_cap,
                          uint8_t *label, uint64_t label_cap, uint64_t *sizes) {
    if (index >= 26 || !guid || !label || !sizes || !guid_cap || !label_cap ||
        guid_cap > INT_MAX || label_cap > INT_MAX) {
        return -1;
    }
    WCHAR root[] = L"A:\\";
    root[0] += (WCHAR)index;
    DWORD mask = GetLogicalDrives();
    if (!mask) { return -1; }
    if (!(mask & (1u << index))) { return 0; }

    DWORD previous;
    if (!SetThreadErrorMode(SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX, &previous)) { return -1; }
    int32_t result = 0;
    UINT kind = GetDriveTypeW(root);
    if (kind == DRIVE_FIXED || kind == DRIVE_REMOVABLE || kind == DRIVE_RAMDISK) {
        WCHAR volume[64], name[MAX_PATH + 1];
        ULARGE_INTEGER available, total;
        if (GetVolumeNameForVolumeMountPointW(root, volume, ARRAYSIZE(volume)) &&
            GetDiskFreeSpaceExW(volume, &available, &total, NULL) &&
            GetVolumeInformationW(volume, name, ARRAYSIZE(name), NULL, NULL, NULL, NULL, 0)) {
            sizes[0] = total.QuadPart;
            sizes[1] = available.QuadPart;
            int a = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, volume, -1,
                                        (char *)guid, (int)guid_cap, NULL, NULL);
            int b = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, name, -1,
                                        (char *)label, (int)label_cap, NULL, NULL);
            result = a && b ? 1 : -1;
        }
    }
    if (!SetThreadErrorMode(previous, NULL)) { return -1; }
    return result;
}
