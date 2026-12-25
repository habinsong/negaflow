using Negaflow.Shell.Library;

namespace Negaflow.Shell.Agent;

/// <summary>여러 장을 번호를 적은 한 판으로 묶습니다.</summary>
internal static class AgentSheet
{
    private const int Columns = 4;
    private const int Gap = 6;
    private const int Label = 22;
    private const byte Background = 31;
    private const int DigitScale = 3;

    /// <summary>가로 3, 세로 5 칸짜리 숫자 모양. 위쪽 줄부터 세 비트씩입니다.</summary>
    private static readonly int[] Digits =
    [
        0b111_101_101_101_111, 0b010_110_010_010_111, 0b111_001_111_100_111, 0b111_001_111_001_111,
        0b101_101_111_001_001, 0b111_100_111_001_111, 0b111_100_111_101_111, 0b111_001_001_001_001,
        0b111_101_111_101_111, 0b111_101_111_001_111,
    ];

    /// <summary>칸은 가장 넓은 사진과 가장 높은 사진에 맞춥니다.</summary>
    public static AgentPixels Compose(IReadOnlyList<AgentPixels> pictures, int firstNumber)
    {
        AgentPixels[] images = [.. pictures.Select(picture => Fit(picture, ThumbnailService.MaximumDimension))];
        int columns = Math.Min(Columns, images.Length), rows = (images.Length + columns - 1) / columns;
        int cellWidth = images.Max(image => image.Width), cellHeight = images.Max(image => image.Height) + Label;
        int width = (columns * (cellWidth + Gap)) - Gap, height = (rows * (cellHeight + Gap)) - Gap;
        byte[] sheet = new byte[width * height * 4];
        for (int offset = 0; offset < sheet.Length; offset += 4)
        {
            sheet[offset] = sheet[offset + 1] = sheet[offset + 2] = Background;
            sheet[offset + 3] = byte.MaxValue;
        }
        for (int index = 0; index < images.Length; ++index)
        {
            AgentPixels image = images[index];
            int left = index % columns * (cellWidth + Gap), top = index / columns * (cellHeight + Gap);
            Write(firstNumber + index, sheet, width, left + 4, top + ((Label - (5 * DigitScale)) / 2));
            top += Label;
            for (int y = 0; y < image.Height; ++y)
            {
                image.Bgra.AsSpan(y * image.Width * 4, image.Width * 4)
                    .CopyTo(sheet.AsSpan((((top + y) * width) + left) * 4));
            }
        }
        return new AgentPixels(sheet, width, height);
    }

    private static void Write(int number, byte[] sheet, int width, int left, int top)
    {
        foreach (char digit in number.ToString(System.Globalization.CultureInfo.InvariantCulture))
        {
            for (int y = 0; y < 5 * DigitScale; ++y)
            {
                for (int x = 0; x < 3 * DigitScale && left + x < width; ++x)
                {
                    if ((Digits[digit - '0'] >> (14 - (y / DigitScale * 3) - (x / DigitScale)) & 1) == 1)
                    {
                        sheet.AsSpan((((top + y) * width) + left + x) * 4, 4).Fill(byte.MaxValue);
                    }
                }
            }
            left += 4 * DigitScale;
        }
    }

    /// <summary>긴 변을 맞춰 줄입니다. 덮는 넓이만큼 섞어 줄이므로 가는 선이 사라지지 않습니다.</summary>
    public static AgentPixels Fit(AgentPixels image, int longEdge)
    {
        double scale = (double)longEdge / Math.Max(image.Width, image.Height);
        if (scale >= 1)
        {
            return image;
        }
        int width = Math.Max(1, (int)Math.Round(image.Width * scale));
        int height = Math.Max(1, (int)Math.Round(image.Height * scale));
        double stepX = (double)image.Width / width, stepY = (double)image.Height / height;
        byte[] result = new byte[width * height * 4];
        for (int y = 0; y < height; ++y)
        {
            double top = y * stepY, bottom = Math.Min(image.Height, (y + 1) * stepY);
            for (int x = 0; x < width; ++x)
            {
                double left = x * stepX, right = Math.Min(image.Width, (x + 1) * stepX);
                double blue = 0, green = 0, red = 0, total = 0;
                for (int row = (int)top; row < bottom; ++row)
                {
                    double weightY = Math.Min(bottom, row + 1) - Math.Max(top, row);
                    for (int column = (int)left; column < right; ++column)
                    {
                        double weight = weightY * (Math.Min(right, column + 1) - Math.Max(left, column));
                        int source = ((row * image.Width) + column) * 4;
                        blue += image.Bgra[source] * weight;
                        green += image.Bgra[source + 1] * weight;
                        red += image.Bgra[source + 2] * weight;
                        total += weight;
                    }
                }
                int target = ((y * width) + x) * 4;
                result[target] = (byte)Math.Round(blue / total);
                result[target + 1] = (byte)Math.Round(green / total);
                result[target + 2] = (byte)Math.Round(red / total);
                result[target + 3] = byte.MaxValue;
            }
        }
        return new AgentPixels(result, width, height);
    }
}
