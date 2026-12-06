package legacy;

public final class Legacy {
  private Legacy() {}

  public static String runtime() {
    return System.getProperty("java.specification.version");
  }
}
