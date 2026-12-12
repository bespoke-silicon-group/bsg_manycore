#if defined(__bsg_newlib) && defined(__bsg_argc) && defined(__bsg_argv)

// crt.S passes these to main(). argv[argc] is a null pointer, as C requires.
int _argc = __bsg_argc;
char* _argv[] = { __bsg_argv, 0 };

#endif
