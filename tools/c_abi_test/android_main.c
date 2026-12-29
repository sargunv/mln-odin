// The entry of the suite and of each exit program on Android, where they are
// libraries that a Java VM's process loads (tools/android_test_host): TestHost
// calls it with the library's path and the program's arguments.
#include <jni.h>
#include <stdlib.h>

int main(int argc, char** argv);

JNIEXPORT jint JNICALL
Java_mlnodin_TestHost_run(JNIEnv* env, jclass host, jobjectArray arguments);

JNIEXPORT jint JNICALL
Java_mlnodin_TestHost_run(JNIEnv* env, jclass host, jobjectArray arguments) {
  (void)host;
  const jsize count = (*env)->GetArrayLength(env, arguments);
  // They live as long as the process.
  char** argv = calloc((size_t)count + 1, sizeof(*argv));
  if (argv == NULL) {
    return EXIT_FAILURE;
  }
  for (jsize i = 0; i < count; i += 1) {
    jobject argument = (*env)->GetObjectArrayElement(env, arguments, i);
    argv[i] = (char*)(*env)->GetStringUTFChars(env, argument, NULL);
  }
  // As the C runtime does for a program. The Java VM may end the process at once
  // instead, with neither the exit handlers nor what stdout has buffered.
  exit(main(count, argv));
}
