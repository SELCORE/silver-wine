/* WinHTTP calls on a request whose connection failed, was cut off or is not there yet: they have to fail, not crash the program.
 * Prints one line per call, ends with 0 when all of them were refused. */
#include <winsock2.h>
#include <windows.h>
#include <winhttp.h>
#include <stdio.h>

static int wrong;
static LONG CALLBACK crashed( EXCEPTION_POINTERS *e )
{
    printf( "CRASHED with %lx\n", e->ExceptionRecord->ExceptionCode );
    ExitProcess( 5 );
}
static void refused( const char *what, BOOL ok )
{
    DWORD error = GetLastError();
    int good = !ok && error == ERROR_WINHTTP_INCORRECT_HANDLE_STATE;
    printf( "%s: %s, error %lu%s\n", what, ok ? "worked" : "refused", error, good ? "" : "  WRONG" );
    wrong |= !good;
}

/* takes connections and cuts each of them off: in the headers, in the body, in a chunk */
static DWORD WINAPI cutter( void *arg )
{
    static const char *const say[] = { "", "HTTP/1.1 200 OK\r\nConte", "HTTP/1.1 200 OK\r\nContent-Length: 5000\r\n\r\nabc",
                                       "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1000\r\nabc" };
    for (int i = 0; ; i = (i + 1) % 4)
    {
        SOCKET s = accept( (SOCKET)arg, NULL, NULL );
        struct linger hard = { 1, 0 };
        char buf[2048];

        recv( s, buf, sizeof(buf), 0 );
        send( s, say[i], strlen( say[i] ), 0 );
        Sleep( 50 );
        setsockopt( s, SOL_SOCKET, SO_LINGER, (void *)&hard, sizeof(hard) );   /* close says "reset" */
        closesocket( s );
    }
    return 0;
}

static void cut_off( HINTERNET ses )
{
    struct sockaddr_in addr = { .sin_family = AF_INET, .sin_addr.s_addr = htonl( INADDR_LOOPBACK ) };
    int len = sizeof(addr);
    SOCKET s = socket( AF_INET, SOCK_STREAM, 0 );
    static char buf[20000];
    HINTERNET con;

    bind( s, (void *)&addr, len );
    listen( s, 8 );
    getsockname( s, (void *)&addr, &len );
    CloseHandle( CreateThread( NULL, 0, cutter, (void *)s, 0, NULL ) );
    con = WinHttpConnect( ses, L"127.0.0.1", ntohs( addr.sin_port ), 0 );
    for (int i = 0; i < 4; i++)
    {
        HINTERNET req = WinHttpOpenRequest( con, NULL, L"/", NULL, NULL, NULL, 0 );
        DWORD total = 0;

        WinHttpSendRequest( req, NULL, 0, NULL, 0, 0, 0 );
        WinHttpReceiveResponse( req, NULL );
        Sleep( 100 );
        for (int j = 0; j < 5; j++)
        {
            DWORD got = 0, there = 0;

            WinHttpQueryDataAvailable( req, &there );
            if (there > 5000) { printf( "cut off %d: %lu bytes to read  WRONG\n", i, there ); wrong = 1; }
            if (WinHttpReadData( req, buf, sizeof(buf), &got )) total += got;
        }
        if (total > 3) { printf( "cut off %d: read %lu bytes of 3  WRONG\n", i, total ); wrong = 1; }
        WinHttpCloseHandle( req );
    }
    WinHttpCloseHandle( con );
}

int main(void)
{
    struct sockaddr_in addr = { .sin_family = AF_INET, .sin_addr.s_addr = htonl( INADDR_LOOPBACK ) };
    int len = sizeof(addr);
    HINTERNET ses, con, req;
    DWORD n = 0;
    WSADATA wsa;
    SOCKET s;

    setvbuf( stdout, NULL, _IONBF, 0 );
    AddVectoredExceptionHandler( 1, crashed );
    WSAStartup( MAKEWORD( 2, 2 ), &wsa );
    s = socket( AF_INET, SOCK_STREAM, 0 );   /* a port that nobody listens on */
    bind( s, (void *)&addr, len );
    getsockname( s, (void *)&addr, &len );
    ses = WinHttpOpen( L"sp", WINHTTP_ACCESS_TYPE_NO_PROXY, NULL, NULL, 0 );
    con = WinHttpConnect( ses, L"127.0.0.1", ntohs( addr.sin_port ), 0 );
    for (int sent = 0; sent < 2; sent++)
    {
        req = WinHttpOpenRequest( con, L"POST", L"/", NULL, NULL, NULL, 0 );
        WinHttpSetOption( req, WINHTTP_OPTION_UPGRADE_TO_WEB_SOCKET, NULL, 0 );
        if (sent && WinHttpSendRequest( req, NULL, 0, NULL, 0, 1, 0 )) return 2;
        SetLastError( 0 );
        refused( sent ? "write after a failed connect" : "write before the send", WinHttpWriteData( req, "x", 1, &n ) );
        SetLastError( 0 );
        refused( sent ? "websocket after a failed connect" : "websocket before the send", WinHttpWebSocketCompleteUpgrade( req, 0 ) != NULL );
        WinHttpCloseHandle( req );
    }
    WinHttpCloseHandle( con );
    cut_off( ses );
    WinHttpCloseHandle( ses );
    return wrong;
}
