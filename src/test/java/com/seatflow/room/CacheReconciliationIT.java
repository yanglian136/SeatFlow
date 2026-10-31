package com.seatflow.room;

import com.seatflow.reservation.ReservationTestSupport;
import com.seatflow.room.service.CacheReconciliationService;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

import java.time.LocalDate;
import java.time.LocalTime;
import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

class CacheReconciliationIT extends ReservationTestSupport {

    @Autowired
    private CacheReconciliationService reconciliationService;

    @Test
    void correctsRedisRemainWhenItDiffersFromDatabase() throws Exception {
        String admin = adminToken();
        long roomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        LocalDate date = LocalDate.now(ZONE).plusDays(1);
        batchSlots(admin, roomId, date, LocalTime.of(8, 0), LocalTime.of(9, 0), 60, 5);
        long slotId = slotIds(roomId, date).get(0);

        String student = registerAndLogin(USER_PREFIX);
        mockMvc.perform(get("/api/rooms/{id}/slots", roomId)
                        .param("date", date.toString())
                        .header("Authorization", bearer(student)))
                .andExpect(status().isOk());
        assertThat(redisTemplate.opsForValue().get(remainKey(slotId))).isEqualTo("5");
        redisTemplate.opsForValue().set(remainKey(slotId), "99");

        reconciliationService.reconcile();

        assertThat(redisTemplate.opsForValue().get(remainKey(slotId))).isEqualTo("5");
    }
}
