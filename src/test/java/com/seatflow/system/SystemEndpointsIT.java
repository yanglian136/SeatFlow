package com.seatflow.system;

import com.seatflow.reservation.ReservationTestSupport;
import org.junit.jupiter.api.Test;

import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

class SystemEndpointsIT extends ReservationTestSupport {

    @Test
    void exposesOpenApiActuatorHealthAndCacheMetrics() throws Exception {
        mockMvc.perform(get("/v3/api-docs"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.info.title").value("SeatFlow 校园自习室预约系统 API"))
                .andExpect(jsonPath("$.components.securitySchemes.bearerAuth.scheme").value("bearer"));

        mockMvc.perform(get("/swagger-ui/index.html"))
                .andExpect(status().isOk());

        mockMvc.perform(get("/actuator/health"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.status").value("UP"));

        mockMvc.perform(get("/actuator/metrics/seatflow.slot_remain.cache.hits"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.name").value("seatflow.slot_remain.cache.hits"));
    }
}
