package com.seatflow.auth.security;

import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.security.CurrentUser;
import com.seatflow.mapper.UserMapper;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.mockito.Mock;
import org.mockito.junit.jupiter.MockitoExtension;

import java.time.Instant;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.Mockito.when;

@ExtendWith(MockitoExtension.class)
class SessionVersionServiceTest {

    @Mock
    private UserMapper userMapper;

    private JwtPayload token(int version) {
        return new JwtPayload(new CurrentUser(7L, "20260007", 0), "jti-7",
                Instant.now().plusSeconds(600), false, version);
    }

    @Test
    void freshTokenIsNotStale() {
        when(userMapper.selectTokenVersion(7L)).thenReturn(4);

        assertThat(new SessionVersionService(userMapper).isStale(token(4))).isFalse();
    }

    @Test
    void tokenMintedBeforeAPasswordChangeIsStale() {
        when(userMapper.selectTokenVersion(7L)).thenReturn(5);

        assertThat(new SessionVersionService(userMapper).isStale(token(4))).isTrue();
    }

    @Test
    void deletedAccountRejectsItsTokens() {
        when(userMapper.selectTokenVersion(7L)).thenReturn(null);

        assertThatThrownBy(() -> new SessionVersionService(userMapper).isStale(token(0)))
                .isInstanceOfSatisfying(BusinessException.class,
                        exception -> assertThat(exception.getCode()).isEqualTo(10002));
    }
}
