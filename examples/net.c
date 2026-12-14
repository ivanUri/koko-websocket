// Loopback TCP and optional TLS for the sequential Zig echo example.
#include <openssl/ssl.h>
#include <openssl/err.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>

extern int run_session(BIO *, const char *, const char *);

static int serve(BIO *tcp, SSL_CTX *ctx, const char *authority, const char *path) {
    int fd = BIO_get_fd(tcp,NULL);
    struct timeval tv = {30,0};
    int rc = 1;
    if (fd < 0 || setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&tv,sizeof tv) ||
        setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&tv,sizeof tv)) goto done;
    if (ctx) {
        BIO *tls = BIO_new_ssl(ctx,authority != NULL);
        SSL *ssl = NULL;
        if (!tls) goto done;
        tcp = BIO_push(tls,tcp);
        if (!BIO_get_ssl(tcp,&ssl) || !ssl) goto done;
        if (authority && (!SSL_set_tlsext_host_name(ssl,"localhost") ||
                          !SSL_set1_host(ssl,"localhost"))) goto done;
        if (BIO_do_handshake(tcp) != 1) goto done;
    }
    rc = run_session(tcp,authority,path);
done:
    if (rc) ERR_print_errors_fp(stderr);
    BIO_free_all(tcp);
    return rc;
}

int echo_main(int argc, char **argv) {
    if (argc < 3) goto usage;
    int test = !strcmp(argv[1],"test-client");
    if (test && argc != 4) goto usage;
    int client = test || !strcmp(argv[1],"client");
    if ((!client && strcmp(argv[1],"server")) ||
        (argc != 3 && argc != (client ? 4 : 5))) goto usage;
    if (!*argv[2] || strlen(argv[2]) > 5 ||
        strspn(argv[2],"0123456789") != strlen(argv[2])) goto usage;
    char addr[64], authority[64];
    snprintf(addr,sizeof addr,"127.0.0.1:%s",argv[2]);
    snprintf(authority,sizeof authority,"localhost:%s",argv[2]);
    signal(SIGPIPE,SIG_IGN);
    SSL_CTX *ctx = NULL;
    if (!test && argc > 3) {
        ctx = SSL_CTX_new(client ? TLS_client_method() : TLS_server_method());
        if (!ctx || !SSL_CTX_set_min_proto_version(ctx,TLS1_2_VERSION)) goto fail;
        if (client) {
            SSL_CTX_set_verify(ctx,SSL_VERIFY_PEER,NULL);
            if (!SSL_CTX_load_verify_locations(ctx,argv[3],NULL)) goto fail;
        } else if (!SSL_CTX_use_certificate_chain_file(ctx,argv[3]) ||
                   !SSL_CTX_use_PrivateKey_file(ctx,argv[4],SSL_FILETYPE_PEM) ||
                   !SSL_CTX_check_private_key(ctx)) goto fail;
    }
    if (client) {
        BIO *tcp = BIO_new_connect(addr);
        if (!tcp || BIO_do_connect(tcp) != 1) { BIO_free(tcp); goto fail; }
        int rc = serve(tcp,ctx,authority,test ? argv[3] : NULL);
        SSL_CTX_free(ctx);
        return rc;
    }
    BIO *listener = BIO_new_accept(addr);
    if (!listener) goto fail;
    BIO_set_bind_mode(listener,BIO_BIND_REUSEADDR);
    if (BIO_do_accept(listener) != 1) { BIO_free(listener); goto fail; }
    while (BIO_do_accept(listener) == 1) {
        BIO *conn = BIO_pop(listener);
        if (conn) serve(conn,ctx,NULL,NULL);
    }
    BIO_free_all(listener);
fail:
    ERR_print_errors_fp(stderr);
    SSL_CTX_free(ctx);
    return 1;
usage:
    fprintf(stderr,"server PORT [cert.pem key.pem] | client PORT [ca.pem] | test-client PORT PATH\n");
    return 2;
}
