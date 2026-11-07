package com.seatflow.room;

import com.seatflow.reservation.ReservationTestSupport;
import io.micrometer.core.instrument.MeterRegistry;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.test.context.TestPropertySource;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

/**
 * The shared board snapshot is a real collapse, not a config line: three polls must build the sweep
 * once and answer the other two from the shared copy. The window is raised to 60 seconds here so the
 * assertion cannot lose a race against a slow CI box; the profile default of 0 (no caching) keeps
 * every other suite reading the board straight after it books a seat.
 *
 * loads/hits are FunctionCounters (monotonic, read with increase() by the snapshot script), so the
 * lookup below asks for a function counter - a gauge lookup would silently return null now.
 */
@TestPropertySource(properties = "seatflow.overview.snapshot-seconds=60")
class OverviewSnapshotIT extends ReservationTestSupport {

    @Autowired
    private MeterRegistry registry;

    private double count(String name) {
        return registry.find(name).functionCounter().count();
    }

    @Test
    void repeatedPollsInsideTheWindowBuildTheSnapshotOnce() throws Exception {
        double loads = count("seatflow.overview.snapshot.loads");
        double hits = count("seatflow.overview.snapshot.hits");

        mockMvc.perform(get("/api/public/overview"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0));
        mockMvc.perform(get("/api/public/overview"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.serverTime").exists());
        mockMvc.perform(get("/api/public/overview"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.serverTime").exists());

        assertThat(count("seatflow.overview.snapshot.loads") - loads).isEqualTo(1.0);
        assertThat(count("seatflow.overview.snapshot.hits") - hits).isEqualTo(2.0);
    }
}
