// Exercises the littlefs DRAM filesystem through newlib: the files built
// into the image by dramfs_mklfs, POSIX file I/O, stdio, directories,
// renaming and removing, and the limits (descriptors and space).
//
// Prints one line per group and the failing checks, then exits with the
// number of failed checks.

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int checks, failures, group_failures;

#define CHECK(cond)                                                          \
  do {                                                                       \
    checks++;                                                                \
    if (!(cond)) {                                                           \
      failures++;                                                            \
      group_failures++;                                                      \
      printf("  FAIL %s:%d: %s (errno %d)\n", __FILE__, __LINE__, #cond,     \
             errno);                                                         \
    }                                                                        \
  } while (0)

// Expect a call to fail with a given errno
#define CHECK_ERR(call, err)                                                 \
  do {                                                                       \
    errno = 0;                                                               \
    int r_ = (call);                                                         \
    CHECK(r_ == -1 && errno == (err));                                       \
  } while (0)

static void group(const char *name, void (*fn)(void)) {
  group_failures = 0;
  fn();
  printf("[%s] %s\n", group_failures ? "FAIL" : " ok ", name);
}

// Deterministic contents for written files
static unsigned char pattern(long i) { return (unsigned char)(i * 7 + (i >> 8)); }

static long file_size(const char *path) {
  struct stat st;
  return stat(path, &st) == 0 ? (long)st.st_size : -1;
}

static int write_all(int fd, const void *buf, size_t len) {
  return write(fd, buf, len) == (ssize_t)len;
}

static int write_file(const char *path, const char *text) {
  FILE *f = fopen(path, "w");
  if (!f) return 0;
  int ok = fputs(text, f) >= 0;
  return (fclose(f) == 0) && ok;
}

static int file_equals(const char *path, const char *text) {
  static char buf[256];
  FILE *f = fopen(path, "r");
  if (!f) return 0;
  size_t n = fread(buf, 1, sizeof(buf) - 1, f);
  fclose(f);
  buf[n] = '\0';
  return strcmp(buf, text) == 0;
}

static unsigned char buf[4096];

// Files that dramfs_mklfs put in the image
static void image_files(void) {
  CHECK(file_equals("hello.txt", "Hello from the littlefs image!\n"));
  CHECK(file_equals("dir/sub/deep.txt", "nested file\n"));
  CHECK(file_equals("/dir/sub/deep.txt", "nested file\n"));

  // 100 numbered lines spanning several blocks
  FILE *f = fopen("lines.txt", "r");
  CHECK(f != NULL);
  if (f) {
    char line[32];
    int n = 0, in_order = 1;
    while (fgets(line, sizeof line, f)) {
      int k;
      n++;
      if (sscanf(line, "line %d", &k) != 1 || k != n) in_order = 0;
    }
    CHECK(n == 100 && in_order);
    CHECK(feof(f) && !ferror(f));
    fclose(f);
  }

  struct stat st;
  CHECK(stat("lines.txt", &st) == 0 && S_ISREG(st.st_mode) && st.st_size == 900);
  CHECK(stat("dir/sub", &st) == 0 && S_ISDIR(st.st_mode));
  CHECK(stat("/", &st) == 0 && S_ISDIR(st.st_mode));
  CHECK_ERR(stat("missing.txt", &st), ENOENT);
  CHECK_ERR(stat("hello.txt/x", &st), ENOTDIR);
}

// open/read/write/lseek/fstat/close on a multi-block file
static void posix_io(void) {
  const long size = 20000;
  int fd = open("big.bin", O_WRONLY | O_CREAT | O_TRUNC, 0644);
  CHECK(fd > 2);
  // Odd chunk sizes, so writes straddle cache and block boundaries
  static const size_t chunks[] = {1, 7, 333, 1024, 4096, 37};
  long off = 0;
  for (int c = 0; off < size; c = (c + 1) % 6) {
    size_t n = chunks[c];
    if (off + (long)n > size) n = (size_t)(size - off);
    for (size_t i = 0; i < n; i++) buf[i] = pattern(off + (long)i);
    CHECK(write_all(fd, buf, n));
    off += (long)n;
  }
  struct stat st;
  CHECK(fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size == size);
  CHECK_ERR(read(fd, buf, 1), EBADF);  // write-only
  CHECK(close(fd) == 0);
  CHECK_ERR(close(fd), EBADF);
  CHECK(file_size("big.bin") == size);

  fd = open("big.bin", O_RDONLY);
  CHECK(fd > 2);
  int same = 1;
  long got = 0;
  ssize_t n;
  while ((n = read(fd, buf, 999)) > 0) {
    for (ssize_t i = 0; i < n; i++) same &= buf[i] == pattern(got + i);
    got += n;
  }
  CHECK(n == 0 && got == size && same);
  CHECK(read(fd, buf, 10) == 0);  // at end of file
  CHECK_ERR(write(fd, buf, 1), EBADF);  // read-only

  // Seeking
  CHECK(lseek(fd, 12345, SEEK_SET) == 12345);
  CHECK(read(fd, buf, 3) == 3 && buf[0] == pattern(12345) && buf[2] == pattern(12347));
  CHECK(lseek(fd, -100, SEEK_CUR) == 12248);
  CHECK(read(fd, buf, 1) == 1 && buf[0] == pattern(12248));
  CHECK(lseek(fd, -1, SEEK_END) == size - 1);
  CHECK(read(fd, buf, 4) == 1 && buf[0] == pattern(size - 1));
  CHECK_ERR(lseek(fd, -1, SEEK_SET), EINVAL);
  CHECK(close(fd) == 0);

  // Writing past the end leaves a hole of zeros
  fd = open("hole.bin", O_RDWR | O_CREAT | O_TRUNC, 0644);
  CHECK(fd > 2 && write_all(fd, "ab", 2));
  CHECK(lseek(fd, 1000, SEEK_SET) == 1000 && write_all(fd, "z", 1));
  CHECK(lseek(fd, 0, SEEK_SET) == 0 && read(fd, buf, 2000) == 1001);
  int zeros = 1;
  for (int i = 2; i < 1000; i++) zeros &= buf[i] == 0;
  CHECK(buf[0] == 'a' && buf[1] == 'b' && zeros && buf[1000] == 'z');
  CHECK(close(fd) == 0);

  // O_RDWR: overwrite in the middle
  fd = open("hole.bin", O_RDWR);
  CHECK(fd > 2 && lseek(fd, 500, SEEK_SET) == 500 && write_all(fd, "MID", 3));
  CHECK(lseek(fd, 499, SEEK_SET) == 499 && read(fd, buf, 5) == 5);
  CHECK(memcmp(buf, "\0MID\0", 5) == 0);
  CHECK(close(fd) == 0 && file_size("hole.bin") == 1001);

  CHECK(unlink("big.bin") == 0 && unlink("hole.bin") == 0);
  CHECK_ERR(unlink("big.bin"), ENOENT);
}

// open() flags
static void open_flags(void) {
  CHECK(write_file("f.txt", "0123456789"));

  // O_APPEND writes at the end, wherever the offset is
  int fd = open("f.txt", O_WRONLY | O_APPEND);
  CHECK(fd > 2 && lseek(fd, 0, SEEK_SET) == 0 && write_all(fd, "AB", 2));
  CHECK(close(fd) == 0 && file_equals("f.txt", "0123456789AB"));

  // O_TRUNC empties it
  fd = open("f.txt", O_WRONLY | O_TRUNC);
  CHECK(fd > 2 && close(fd) == 0 && file_size("f.txt") == 0);

  // O_CREAT | O_EXCL fails on an existing file
  CHECK_ERR(open("f.txt", O_WRONLY | O_CREAT | O_EXCL, 0644), EEXIST);
  fd = open("new.txt", O_WRONLY | O_CREAT | O_EXCL, 0644);
  CHECK(fd > 2 && close(fd) == 0 && file_size("new.txt") == 0);

  CHECK_ERR(open("nothere.txt", O_RDONLY), ENOENT);
  CHECK_ERR(open("nodir/f.txt", O_WRONLY | O_CREAT, 0644), ENOENT);
  CHECK_ERR(open("dir", O_WRONLY), EISDIR);

  CHECK(unlink("f.txt") == 0 && unlink("new.txt") == 0);
}

// stdio on top of the file descriptors
static void stdio(void) {
  FILE *f = fopen("s.txt", "w");
  CHECK(f != NULL);
  CHECK(fprintf(f, "%d %s %x\n", 42, "words", 0xbeef) == 14);
  CHECK(fclose(f) == 0);

  f = fopen("s.txt", "a");
  CHECK(f != NULL && fputs("more\n", f) >= 0 && fclose(f) == 0);
  CHECK(file_equals("s.txt", "42 words beef\nmore\n"));

  f = fopen("s.txt", "r");
  int a = 0, x = 0;
  char word[16] = "";
  CHECK(f != NULL && fscanf(f, "%d %15s %x", &a, word, &x) == 3);
  CHECK(a == 42 && strcmp(word, "words") == 0 && x == 0xbeef);
  CHECK(fgetc(f) == '\n' && ungetc('M', f) == 'M' && fgetc(f) == 'M');
  CHECK(ftell(f) == 14);
  CHECK(fseek(f, -5, SEEK_END) == 0 && fgetc(f) == 'm');
  rewind(f);
  CHECK(fgetc(f) == '4');
  CHECK(fclose(f) == 0);

  // r+ overwrites in place; w+ truncates and can read back
  f = fopen("s.txt", "r+");
  CHECK(f != NULL && fseek(f, 3, SEEK_SET) == 0 && fputs("WORDS", f) >= 0);
  CHECK(fclose(f) == 0 && file_equals("s.txt", "42 WORDS beef\nmore\n"));

  f = fopen("s.txt", "w+");
  CHECK(f != NULL && fputs("fresh", f) >= 0 && fflush(f) == 0);
  rewind(f);
  CHECK(fgets((char *)buf, sizeof buf, f) && strcmp((char *)buf, "fresh") == 0);
  CHECK(fclose(f) == 0);

  // Larger than stdio's buffer, through fwrite/fread
  f = fopen("s.bin", "wb");
  for (int i = 0; i < 3000; i++) buf[i] = pattern(i);
  CHECK(f != NULL && fwrite(buf, 1, 3000, f) == 3000 && fclose(f) == 0);
  memset(buf, 0, 3000);
  f = fopen("s.bin", "rb");
  CHECK(f != NULL && fread(buf, 1, 4000, f) == 3000 && feof(f));
  int same = 1;
  for (int i = 0; i < 3000; i++) same &= buf[i] == pattern(i);
  CHECK(same && fclose(f) == 0);

  CHECK(fopen("nothere.txt", "r") == NULL && errno == ENOENT);
  CHECK(remove("s.txt") == 0 && remove("s.bin") == 0);
}

// mkdir/rmdir and files in directories
static void directories(void) {
  struct stat st;
  CHECK(mkdir("d1", 0755) == 0);
  CHECK_ERR(mkdir("d1", 0755), EEXIST);
  CHECK(mkdir("d1/d2", 0755) == 0 && mkdir("d1/d2/d3", 0755) == 0);
  CHECK_ERR(mkdir("nodir/d", 0755), ENOENT);
  CHECK(stat("d1/d2/d3", &st) == 0 && S_ISDIR(st.st_mode));

  CHECK(write_file("d1/d2/d3/leaf.txt", "leaf\n"));
  CHECK(file_equals("d1/d2/d3/leaf.txt", "leaf\n"));
  CHECK_ERR(rmdir("d1/d2/d3"), ENOTEMPTY);
  CHECK_ERR(rmdir("d1/d2/d3/leaf.txt"), ENOTDIR);
  CHECK_ERR(rmdir("d1/nothere"), ENOENT);

  CHECK(unlink("d1/d2/d3/leaf.txt") == 0);
  CHECK(rmdir("d1/d2/d3") == 0 && rmdir("d1/d2") == 0);
  CHECK_ERR(stat("d1/d2", &st), ENOENT);
  // remove() takes empty directories too
  CHECK(remove("d1") == 0);
  CHECK_ERR(stat("d1", &st), ENOENT);

  // Many files in one directory
  CHECK(mkdir("many", 0755) == 0);
  char name[32], text[32];
  for (int i = 0; i < 10; i++) {
    snprintf(name, sizeof name, "many/file%02d", i);
    snprintf(text, sizeof text, "contents %d\n", i);
    CHECK(write_file(name, text));
  }
  for (int i = 0; i < 10; i++) {
    snprintf(name, sizeof name, "many/file%02d", i);
    snprintf(text, sizeof text, "contents %d\n", i);
    CHECK(file_equals(name, text));
  }
  for (int i = 0; i < 10; i++) {
    snprintf(name, sizeof name, "many/file%02d", i);
    CHECK(remove(name) == 0);
  }
  CHECK(rmdir("many") == 0);
}

// rename() and link(); newlib's rename() is a link and an unlink
static void rename_link(void) {
  CHECK(write_file("r1.txt", "renamed\n"));
  CHECK(rename("r1.txt", "r2.txt") == 0);
  CHECK(file_size("r1.txt") == -1 && file_equals("r2.txt", "renamed\n"));

  CHECK(mkdir("rdir", 0755) == 0);
  CHECK(rename("r2.txt", "rdir/r3.txt") == 0);
  CHECK(file_equals("rdir/r3.txt", "renamed\n"));
  CHECK(rename("nothere.txt", "x.txt") == -1 && errno == ENOENT);

  // link() copies: littlefs has no hard links
  CHECK(link("rdir/r3.txt", "copy.txt") == 0);
  CHECK(file_equals("copy.txt", "renamed\n") && file_equals("rdir/r3.txt", "renamed\n"));
  CHECK_ERR(link("rdir/r3.txt", "copy.txt"), EEXIST);
  CHECK_ERR(link("rdir", "dlink"), EPERM);

  CHECK(remove("copy.txt") == 0 && remove("rdir/r3.txt") == 0 && rmdir("rdir") == 0);
}

// The standard streams are the console, not files
static void std_fds(void) {
  struct stat st;
  CHECK(fstat(STDOUT_FILENO, &st) == 0 && S_ISCHR(st.st_mode));
  CHECK(isatty(STDIN_FILENO) && isatty(STDOUT_FILENO) && isatty(STDERR_FILENO));
  CHECK_ERR(write(STDIN_FILENO, "x", 1), EBADF);
  CHECK_ERR(read(STDOUT_FILENO, buf, 1), EBADF);
  CHECK_ERR(read(1000, buf, 1), EBADF);
}

// Running out of descriptors
static void fd_limit(void) {
  static int fds[512];
  int n = 0;
  int fd;
  errno = 0;
  while (n < 512 && (fd = open("hello.txt", O_RDONLY)) >= 0) fds[n++] = fd;
  CHECK(n > 0 && n < 512 && errno == EMFILE);
  // Every one of them works
  int ok = 1;
  for (int i = 0; i < n; i++) ok &= read(fds[i], buf, 5) == 5 && memcmp(buf, "Hello", 5) == 0;
  CHECK(ok);
  ok = 1;
  for (int i = 0; i < n; i++) ok &= close(fds[i]) == 0;
  CHECK(ok);
  printf("  %d descriptors open at once\n", n);

  // Closing frees the slots again
  fd = open("hello.txt", O_RDONLY);
  CHECK(fd > 2 && close(fd) == 0);
}

// Running out of space, and getting it back
static void space(void) {
  int fd = open("fill.bin", O_WRONLY | O_CREAT | O_TRUNC, 0644);
  CHECK(fd > 2);
  for (int i = 0; i < 1024; i++) buf[i] = pattern(i);
  long total = 0;
  ssize_t n;
  errno = 0;
  while ((n = write(fd, buf, 1024)) == 1024) total += n;
  CHECK(n == -1 && errno == ENOSPC);
  close(fd);
  printf("  filled the image after %ld KiB\n", total / 1024);

  // Removing the file frees its blocks
  CHECK(remove("fill.bin") == 0);
  fd = open("after.bin", O_WRONLY | O_CREAT | O_TRUNC, 0644);
  CHECK(fd > 2);
  long again = 0;
  while (again < total / 2 && write(fd, buf, 1024) == 1024) again += 1024;
  CHECK(again >= total / 2 && close(fd) == 0);
  CHECK(remove("after.bin") == 0);

  // The image files survived
  CHECK(file_equals("hello.txt", "Hello from the littlefs image!\n"));
}

int main(void) {
  printf("littlefs test\n");
  group("files in the image", image_files);
  group("POSIX I/O", posix_io);
  group("open flags", open_flags);
  group("stdio", stdio);
  group("directories", directories);
  group("rename and link", rename_link);
  group("standard streams", std_fds);
  group("descriptor limit", fd_limit);
  group("out of space", space);
  printf("%d checks, %d failed\n", checks, failures);
  return failures;
}
