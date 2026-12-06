package legacy;

import static org.junit.jupiter.api.Assertions.assertEquals;

import org.junit.jupiter.api.Test;

class LegacyTest {
  @Test
  void runsOnJava21() {
    assertEquals("21", Legacy.runtime());
  }
}
