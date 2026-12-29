/* Exercise the actual client, but never probe the user's Discord pipes. */
#define PC_DISCORD_PIPE "\\\\.\\pipe\\playcaddy-discord-smoke-%u"
#include "../discord_ipc.c"

enum scenario { FRAGMENTED, STALLED, DISCONNECT, OVERSIZE, UNKNOWN, CLOSED, REJECTED };
struct peer { HANDLE pipe; enum scenario mode; };

static BOOL put(HANDLE pipe, const void *buf, DWORD n) {
    DWORD written;
    return WriteFile(pipe, buf, n, &written, NULL) && written == n;
}
static BOOL expect(HANDLE pipe, uint32_t op, const char *part) {
    DWORD n;
    uint32_t h[2];
    char buf[512];
    if (!ReadFile(pipe,h,8,&n,NULL) || n != 8 || h[0] != op || h[1] >= sizeof buf) { return FALSE; }
    if (!ReadFile(pipe,buf,h[1],&n,NULL) || n != h[1]) { return FALSE; }
    buf[n] = 0;
    return strstr(buf,part) != NULL;
}
static DWORD WINAPI simulate(void *arg) {
    struct peer *p = arg;
    HANDLE pipe = p->pipe;
    if (!ConnectNamedPipe(pipe,NULL) && GetLastError() != ERROR_PIPE_CONNECTED) { return 1; }
    if (!expect(pipe,HANDSHAKE,"client_id")) { return 2; }
    if (p->mode == STALLED) { Sleep(550); return 0; }
    const char ready[] = "{\"cmd\":\"DISPATCH\",\"evt\":\"READY\"}";
    uint32_t h[] = {FRAME,sizeof ready - 1};
    if (p->mode >= OVERSIZE && p->mode != REJECTED) {
        if (p->mode == OVERSIZE) { h[1] = MAX_FRAME + 1; }
        else { h[0] = p->mode == UNKNOWN ? 17 : CLOSE_FRAME; }
        return !put(pipe,h,8);
    }
    if (!put(pipe,h,3)) { return 3; }
    Sleep(12);
    if (!put(pipe,(BYTE *)h+3,5) || !put(pipe,ready,4)) { return 4; }
    if (p->mode == DISCONNECT) {
        FlushFileBuffers(pipe);
        DisconnectNamedPipe(pipe);
        return 0;
    }
    Sleep(12);
    if (!put(pipe,ready+4,h[1]-4) || !expect(pipe,FRAME,"SET_ACTIVITY")) { return 5; }
    const char *reply = p->mode == REJECTED ? "{\"cmd\":\"SET_ACTIVITY\",\"nonce\":\"2\",\"evt\":\"ERROR\"}"
                                            : "{\"cmd\":\"SET_ACTIVITY\",\"nonce\":\"1\",\"evt\":null}";
    uint32_t both[5] = {PING,4,0x676e6970,FRAME,(uint32_t)strlen(reply)};
    if (!put(pipe,both,sizeof both) || !put(pipe,reply,both[4]) || !expect(pipe,PONG,"ping")) { return 6; }
    return 0;
}
int main(void) {
    for (int i = FRAGMENTED; i <= REJECTED; ++i) {
        struct peer p = {CreateNamedPipeA("\\\\.\\pipe\\playcaddy-discord-smoke-0",
            PIPE_ACCESS_DUPLEX | FILE_FLAG_FIRST_PIPE_INSTANCE, PIPE_REJECT_REMOTE_CLIENTS,
            1,4096,4096,0,NULL),(enum scenario)i};
        if (p.pipe == INVALID_HANDLE_VALUE) { return 1; }
        HANDLE thread = CreateThread(NULL,0,simulate,&p,0,NULL);
        if (!thread) { return 2; }
        ULONGLONG start = GetTickCount64();
        int result = pc_discord_probe((const uint8_t *)"123456",250);
        if (!result) { result = pc_discord_clear_activity(250); }
        ULONGLONG elapsed = GetTickCount64()-start;
        pc_discord_close();
        DWORD status;
        if (WaitForSingleObject(thread,2000) != WAIT_OBJECT_0 || !GetExitCodeThread(thread,&status) || status ||
            (result == 0) != (i == FRAGMENTED) || (i == STALLED && (elapsed < 200 || elapsed > 450))) {
            fprintf(stderr,"Discord smoke case %d failed (%d)\n",i,result);
            return 3;
        }
        CloseHandle(thread);
        CloseHandle(p.pipe);
    }
    puts("Discord IPC: 7 passed");
    return 0;
}
