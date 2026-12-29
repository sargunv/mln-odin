package mlnodin;

/**
 * Runs a program of this tree, built as a library for Android, in a Java VM's process, so
 * that it has what an app's code has: launcher.sh starts this class with app_process, which
 * starts Android's runtime as it does for an app.
 *
 * <p>Arguments: the library's path and the program's arguments. Exits with the program's
 * status.
 */
public final class TestHost {
    private TestHost() {}

    public static void main(String[] arguments) {
        System.load(arguments[0]);
        System.exit(run(arguments));
    }

    /** The library's (support/test_host): runs the program with the arguments. */
    private static native int run(String[] arguments);
}
