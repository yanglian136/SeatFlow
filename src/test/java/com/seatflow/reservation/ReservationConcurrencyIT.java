package com.seatflow.reservation;

import com.seatflow.common.exception.BusinessException;
import com.seatflow.reservation.dto.CreateReservationRequest;
import com.seatflow.reservation.service.ReservationService;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.security.crypto.password.PasswordEncoder;

import java.time.LocalDate;
import java.time.LocalTime;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;

class ReservationConcurrencyIT extends ReservationTestSupport {

    private static final int USERS = 200;
    private static final int CAPACITY = 50;

    @Autowired
    private ReservationService reservationService;

    @Autowired
    private PasswordEncoder passwordEncoder;

    @Test
    void twoHundredConcurrentUsersNeverOversellFiftySeats() throws Exception {
        String admin = adminToken();
        long roomId = createRoom(admin, uniqueRoomName("IT-CONC-ROOM-"));
        LocalDate date = LocalDate.now(ZONE).plusDays(1);
        batchSlots(admin, roomId, date, LocalTime.of(8, 0), LocalTime.of(10, 0), 120, CAPACITY);
        long slotId = slotIds(roomId, date).get(0);

        String suffix = UUID.randomUUID().toString().replace("-", "").substring(0, 8);
        String studentPrefix = CONC_PREFIX + suffix + "-";
        String hash = passwordEncoder.encode("Password@123");
        List<Object[]> users = new ArrayList<>(USERS);
        for (int i = 0; i < USERS; i++) {
            users.add(new Object[]{studentPrefix + i, hash, "并发用户", 0, 0});
        }
        jdbcTemplate.batchUpdate("""
                INSERT INTO `user` (student_no, password, nickname, role, violation_count)
                VALUES (?, ?, ?, ?, ?)
                """, users);
        List<Long> userIds = jdbcTemplate.queryForList(
                "SELECT id FROM `user` WHERE student_no LIKE ? ORDER BY id",
                Long.class, studentPrefix + "%");
        assertThat(userIds).hasSize(USERS);

        AtomicInteger success = new AtomicInteger();
        AtomicInteger noRemaining = new AtomicInteger();
        AtomicInteger otherErrors = new AtomicInteger();
        ConcurrentLinkedQueue<Throwable> errors = new ConcurrentLinkedQueue<>();
        ExecutorService pool = Executors.newFixedThreadPool(USERS);
        CountDownLatch ready = new CountDownLatch(USERS);
        CountDownLatch start = new CountDownLatch(1);
        List<Future<?>> futures = new ArrayList<>(USERS);
        try {
            for (Long userId : userIds) {
                futures.add(pool.submit(() -> {
                    ready.countDown();
                    try {
                        if (!start.await(30, TimeUnit.SECONDS)) {
                            throw new IllegalStateException("concurrent start timed out");
                        }
                        reservationService.create(userId, new CreateReservationRequest(slotId));
                        success.incrementAndGet();
                    } catch (BusinessException exception) {
                        if (exception.getCode() == 30004) {
                            noRemaining.incrementAndGet();
                        } else {
                            otherErrors.incrementAndGet();
                            errors.add(exception);
                        }
                    } catch (Throwable throwable) {
                        otherErrors.incrementAndGet();
                        errors.add(throwable);
                    }
                }));
            }
            assertThat(ready.await(30, TimeUnit.SECONDS)).isTrue();
            start.countDown();
            for (Future<?> future : futures) {
                future.get(120, TimeUnit.SECONDS);
            }
        } finally {
            pool.shutdownNow();
            pool.awaitTermination(10, TimeUnit.SECONDS);
        }

        assertThat(otherErrors.get())
                .as("unexpected failures: %s", errors)
                .isZero();
        assertThat(success.get()).isEqualTo(CAPACITY);
        assertThat(noRemaining.get()).isEqualTo(USERS - CAPACITY);

        Long reservationCount = jdbcTemplate.queryForObject(
                "SELECT COUNT(*) FROM reservation WHERE slot_id = ?", Long.class, slotId);
        Integer dbRemaining = jdbcTemplate.queryForObject(
                "SELECT remaining FROM time_slot WHERE id = ?", Integer.class, slotId);
        assertThat(reservationCount).isEqualTo(CAPACITY);
        assertThat(dbRemaining).isZero();
        assertThat(redisTemplate.opsForValue().get(remainKey(slotId))).isEqualTo("0");
    }
}
