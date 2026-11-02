package com.seatflow.auth.security;

import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.exception.ErrorCode;
import com.seatflow.mapper.UserMapper;
import lombok.RequiredArgsConstructor;
import org.springframework.stereotype.Service;

/**
 * Per-user token version, read straight from MySQL on each authenticated request. Password change
 * or admin reset bumps it, so every token minted earlier stops working at once - which a jti
 * blacklist cannot express, because the other sessions' jtis are unknowable.
 *
 * A Redis copy of this value was deliberately rejected: a concurrent read could write the
 * pre-commit version back into the cache after a bump, which would keep stale tokens alive for
 * the cache TTL. The guarantee here is worth one covering primary-key read.
 */
@Service
@RequiredArgsConstructor
public class SessionVersionService {

    private final UserMapper userMapper;

    public int current(Long userId) {
        Integer stored = userMapper.selectTokenVersion(userId);
        if (stored == null) {
            // The account is gone; its tokens are not valid any more.
            throw new BusinessException(ErrorCode.UNAUTHORIZED);
        }
        return stored;
    }

    public boolean isStale(JwtPayload token) {
        return token.tokenVersion() != current(token.user().id());
    }
}
