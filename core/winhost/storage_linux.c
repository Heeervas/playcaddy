// Same ABI as Windows. The portable local volume at index zero mounts
// at /; tests can instead supply arbitrary inventories through StorageHost.
#include <stdint.h>
#include <stdio.h>
#include <sys/stat.h>
#include <sys/statvfs.h>

int32_t pc_storage_volume(uint32_t index, uint8_t *guid, uint64_t guid_cap,
                          uint8_t *label, uint64_t label_cap, uint64_t *sizes) {
    if (index >= 26 || !guid || !label || !sizes || !guid_cap || !label_cap) { return -1; }
    if (index) { return 0; }
    struct stat identity;
    struct statvfs space;
    if (stat("/", &identity) || statvfs("/", &space)) { return -1; }
    int n = snprintf((char *)guid, guid_cap, "dev:%llu", (unsigned long long)identity.st_dev);
    if (n < 0 || (uint64_t)n >= guid_cap) { return -1; }
    label[0] = 0;
    sizes[0] = (uint64_t)space.f_blocks * space.f_frsize;
    sizes[1] = (uint64_t)space.f_bavail * space.f_frsize;
    return 1;
}
