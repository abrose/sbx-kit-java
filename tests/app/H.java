// The check's Java HTTPS probe, outside the Maven sources: `java H.java` exits 0 when Central answers 200.
// No options: the proxy comes from JAVA_TOOL_OPTIONS (sbx), the trust from the JDK's cacerts (the kit).
public class H {
  public static void main(String[] a) throws Exception {
    var c = java.net.http.HttpClient.newBuilder().proxy(java.net.ProxySelector.getDefault()).build();
    var r = java.net.http.HttpRequest.newBuilder(java.net.URI.create("https://repo.maven.apache.org/maven2/")).build();
    System.exit(c.send(r, java.net.http.HttpResponse.BodyHandlers.discarding()).statusCode() == 200 ? 0 : 1);
  }
}
