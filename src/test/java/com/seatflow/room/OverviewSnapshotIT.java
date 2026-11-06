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
 * The 5 second board snapshot is a real collapse, not a config line: three polls must build the
 * sweep once and answer the other two from the shared copy. The window is raised to 60 seconds here
 * so the assertion cannot lose a race against a slow CI box; the profile default of 0 (no caching)
 * keeps every other suite reading the board straight after it books a seat.
 */
@TestPropertySource(properties = "seatflow.overview.snapshot-seconds=60")
class OverviewSnapshotIT extends ReservationTestSupport {

    @Autowired
    private MeterRegistry registry;

    private double gauge(String name) {
        return registry.find(name).gauge().value();
    }

    @Test
    void repeatedPollsInsideTheWindowBuildTheSnapshotOnce() throws Exception {
        double loads = gauge("seatflow.overview.snapshot.loads");
        double hits = gauge("seatflow.overview.snapshot.hits");

        mockMvc.perform(get("/api/public/overview"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0));
        mockMvc.perform(get("/api/public/overview"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.serverTime").exists());
        mockMvc.perform(get("/api/public/overview"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.serverTime").exists());

        assertThat(gauge("seatflow.overview.snapshot.loads") - loads).isEqualTo(1.0);
        assertThat(gauge("seatflow.overview.snapshot.hits") - hits).isEqualTo(2.0);
    }
}
