package com.seatflow.auth.service;

import com.seatflow.auth.dto.CaptchaResponse;
import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.exception.ErrorCode;
import lombok.RequiredArgsConstructor;
import org.springframework.dao.DataAccessException;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.stereotype.Service;
import org.springframework.util.StringUtils;

import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.time.Duration;
import java.util.Base64;
import java.util.Locale;
import java.util.UUID;

@Service
@RequiredArgsConstructor
public class CaptchaService {

    public static final String KEY_PREFIX = "seatflow:captcha:";

    private static final int CODE_LENGTH = 4;
    private static final Duration TTL = Duration.ofMinutes(2);
    private static final char[] ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".toCharArray();

    private final StringRedisTemplate redisTemplate;
    private final SecureRandom random = new SecureRandom();

    public CaptchaResponse generate() {
        String captchaId = UUID.randomUUID().toString();
        StringBuilder code = new StringBuilder(CODE_LENGTH);
        for (int i = 0; i < CODE_LENGTH; i++) {
            code.append(ALPHABET[random.nextInt(ALPHABET.length)]);
        }
        String svg = buildSvg(code.toString());
        String image = "data:image/svg+xml;base64,"
                + Base64.getEncoder().encodeToString(svg.getBytes(StandardCharsets.UTF_8));
        try {
            redisTemplate.opsForValue().set(KEY_PREFIX + captchaId, code.toString(), TTL);
        } catch (DataAccessException exception) {
            throw new BusinessException(ErrorCode.DEPENDENCY_UNAVAILABLE);
        }
        return new CaptchaResponse(captchaId, image, TTL.toSeconds());
    }

    public void verify(String captchaId, String captchaCode) {
        if (!StringUtils.hasText(captchaId) || !StringUtils.hasText(captchaCode)) {
            throw new BusinessException(ErrorCode.CAPTCHA_INVALID);
        }
        String key = KEY_PREFIX + captchaId.trim();
        String expected;
        try {
            expected = redisTemplate.opsForValue().get(key);
        } catch (DataAccessException exception) {
            throw new BusinessException(ErrorCode.DEPENDENCY_UNAVAILABLE);
        }
        try {
            redisTemplate.delete(key);
        } catch (DataAccessException ignored) {
            // The captcha is single-use; Redis deletion failure must not turn a correct code into success.
        }
        if (expected == null || !expected.equalsIgnoreCase(captchaCode.trim())) {
            throw new BusinessException(ErrorCode.CAPTCHA_INVALID);
        }
    }

    private String buildSvg(String code) {
        StringBuilder svg = new StringBuilder(1024);
        svg.append("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"120\" height=\"40\" viewBox=\"0 0 120 40\">");
        svg.append("<rect width=\"120\" height=\"40\" rx=\"6\" fill=\"#f3f7fc\"/>");
        for (int i = 0; i < 5; i++) {
            svg.append("<path d=\"M").append(random.nextInt(120)).append(' ').append(random.nextInt(40))
                    .append(" L").append(random.nextInt(120)).append(' ').append(random.nextInt(40))
                    .append("\" stroke=\"").append(randomColor(130, 220))
                    .append("\" stroke-width=\"1\" opacity=\"0.5\"/>");
        }
        for (int i = 0; i < CODE_LENGTH; i++) {
            int x = 12 + i * 27 + random.nextInt(5);
            int y = 27 + random.nextInt(5);
            int angle = random.nextInt(21) - 10;
            svg.append("<text x=\"").append(x).append("\" y=\"").append(y)
                    .append("\" font-family=\"Arial, Helvetica, sans-serif\" font-size=\"26\" font-weight=\"700\" fill=\"")
                    .append(randomColor(30, 110)).append("\" transform=\"rotate(")
                    .append(angle).append(' ').append(x).append(' ').append(y).append(")\">")
                    .append(code.charAt(i)).append("</text>");
        }
        for (int i = 0; i < 24; i++) {
            svg.append("<circle cx=\"").append(random.nextInt(120)).append("\" cy=\"")
                    .append(random.nextInt(40)).append("\" r=\"1\" fill=\"")
                    .append(randomColor(120, 210)).append("\" opacity=\"0.45\"/>");
        }
        svg.append("</svg>");
        return svg.toString();
    }

    private String randomColor(int min, int max) {
        int range = max - min;
        int red = min + random.nextInt(range);
        int green = min + random.nextInt(range);
        int blue = min + random.nextInt(range);
        return String.format(Locale.ROOT, "#%02x%02x%02x", red, green, blue);
    }
}
