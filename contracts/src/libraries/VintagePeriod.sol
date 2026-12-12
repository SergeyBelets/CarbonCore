// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

/// @title VintagePeriod
/// @notice Vintage period length: a period starting exactly on 1 January 00:00:00 UTC is a calendar
///         year (365 or 366 days); any other start gives 365 days.
library VintagePeriod {
    uint256 internal constant DAY = 1 days;
    uint64 internal constant YEAR = 365 days;

    function endOf(uint64 periodStart) internal pure returns (uint64) {
        if (periodStart % DAY != 0) return periodStart + YEAR;
        (uint256 y, uint256 m, uint256 d) = civilFromDays(periodStart / DAY);
        if (m != 1 || d != 1) return periodStart + YEAR;
        return periodStart + uint64(isLeap(y) ? 366 days : 365 days);
    }

    function isLeap(uint256 y) internal pure returns (bool) {
        return (y % 4 == 0 && y % 100 != 0) || y % 400 == 0;
    }

    /// @dev Howard Hinnant's civil_from_days for non-negative day counts since 1970-01-01.
    function civilFromDays(uint256 z) internal pure returns (uint256 y, uint256 m, uint256 d) {
        z += 719_468;
        uint256 era = z / 146_097;
        uint256 doe = z - era * 146_097;
        uint256 yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
        y = yoe + era * 400;
        uint256 doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        uint256 mp = (5 * doy + 2) / 153;
        d = doy - (153 * mp + 2) / 5 + 1;
        m = mp < 10 ? mp + 3 : mp - 9;
        if (m <= 2) y += 1;
    }
}
