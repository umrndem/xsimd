#include <xsimd/xsimd.hpp>
#include <array>
#include <cstdlib>
#include <iomanip>
#include <iostream>
#include <limits>

#if XSIMD_WITH_AVX512F
using wide_batch = xsimd::batch<double, xsimd::avx512f>;
using wide_mask = xsimd::batch<uint64_t, xsimd::avx512f>;

__attribute__((noinline)) wide_mask dynamic_mask(unsigned n)
{
    volatile uint64_t values[8];
    std::array<uint64_t, 8> loaded;
    for (unsigned i = 0; i < 8; ++i)
        values[i] = i < n ? i + n : (i % n) + n;
    for (unsigned i = 0; i < 8; ++i)
        loaded[i] = values[i];
    return wide_mask::load_unaligned(loaded.data());
}

template <unsigned N, class Op>
wide_batch step(wide_batch input, Op op, bool dynamic)
{
    auto mask = dynamic ? dynamic_mask(N)
                        : xsimd::make_batch_constant<uint64_t,
                              xsimd::kernel::detail::split_high<uint64_t, N>, xsimd::avx512f>().as_batch();
    auto split = xsimd::kernel::swizzle(input, mask, xsimd::avx512f {});
    return op(split, input);
}

template <class Op>
double mask_reduce(wide_batch input, Op op, bool dynamic)
{
    input = step<4>(input, op, dynamic);
    input = step<2>(input, op, dynamic);
    input = step<1>(input, op, dynamic);
    return input.get(0);
}
#endif

int main(int argc, char** argv)
{
    std::cout << std::unitbuf << std::setprecision(17);
    using batch = xsimd::batch<double>;
    const double magnitude = argc > 1 ? std::strtod(argv[1], nullptr) : std::numeric_limits<double>::max();
    std::cout << "DEFAULT_ARCH " << batch::arch_type::name() << " DOUBLE_LANES " << batch::size << '\n';
    unsigned failures = 0;
    for (unsigned lane = 0; lane < batch::size; ++lane)
    {
        for (bool maximum : {true, false})
        {
            std::array<double, batch::size> values;
            values.fill(1.0);
            const double expected = maximum ? magnitude : -magnitude;
            values[lane] = expected;
            const batch input = batch::load_unaligned(values.data());
            std::cout << "BEGIN lane=" << lane << " operation=" << (maximum ? "max" : "min") << " expected=" << expected << '\n';
            const double actual = maximum ? xsimd::reduce_max(input) : xsimd::reduce_min(input);
            std::cout << "NORMAL lane=" << lane << " actual=" << actual << " equal=" << (actual == expected) << '\n';
            failures += actual != expected;
#if XSIMD_WITH_AVX512F
            std::array<double, 8> wide_values;
            wide_values.fill(1.0);
            if (lane < 8)
            {
                wide_values[lane] = expected;
                const auto wide = wide_batch::load_unaligned(wide_values.data());
                for (bool dynamic : {false, true})
                {
                    const double result = maximum
                        ? mask_reduce(wide, [](wide_batch x, wide_batch y) { return xsimd::max(x, y); }, dynamic)
                        : mask_reduce(wide, [](wide_batch x, wide_batch y) { return xsimd::min(x, y); }, dynamic);
                    std::cout << (dynamic ? "DYNAMIC_MASK" : "AS_BATCH_MASK") << " lane=" << lane
                              << " actual=" << result << " equal=" << (result == expected) << '\n';
                    failures += result != expected;
                }
            }
#endif
        }
    }
    std::cout << "PROBE_MISMATCHES " << failures << '\n';
    return failures ? 1 : 0;
}
