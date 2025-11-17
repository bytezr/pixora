package processor

import (
	"fmt"
	"image"
	"image/color"

	"github.com/disintegration/imaging"
)

// 强度级别常量（通用，用于颗粒、色彩增强等）
const (
	StrengthOff    = "Off"
	StrengthWeak   = "Weak"
	StrengthStrong = "Strong"
)

// 颗粒大小常量
const (
	GrainSizeSmall = "Small"
	GrainSizeLarge = "Large"
)

// 动态范围常量
const (
	DR100 = "DR100"
	DR200 = "DR200"
	DR400 = "DR400"
)

// LUT 滤镜模板
type LUT struct {
	Name        string
	Description string
	Params      LUTParams
}

// LUTParams LUT 参数
type LUTParams struct {
	// 动态范围 (DR100, DR200, DR400)
	DynamicRange string

	// 白平衡
	Temperature int // 色温 K
	WBRed       int // 红色偏移 (-9 到 +9)
	WBBlue      int // 蓝色偏移 (-9 到 +9)

	// 色调曲线
	Highlight float64 // 高光调整 (-2 到 +4)
	Shadow    float64 // 阴影调整 (-2 到 +4)

	// 色彩
	Color      float64 // 色彩饱和度 (-4 到 +4)
	Saturation float64 // 饱和度调整

	// 细节
	Sharpness      float64 // 锐度 (-4 到 +4)
	Clarity        float64 // 清晰度 (-4 到 +4)
	NoiseReduction float64 // 降噪 (-4 到 +4)

	// 颗粒效果
	GrainStrength string // StrengthOff, StrengthWeak, StrengthStrong
	GrainSize     string // GrainSizeSmall, GrainSizeLarge

	// 色彩增强
	ColorChrome     string // StrengthOff, StrengthWeak, StrengthStrong
	ColorChromeBlue string // StrengthOff, StrengthWeak, StrengthStrong

	// 曝光补偿
	ExposureComp float64 // 曝光补偿 (-2 到 +2)
}

// 预设 LUT 模板
var PresetLUTs = map[string]LUT{
	"NN": {
		Name:        "Nostalgic Neg",
		Description: "胶片模拟：怀旧负片",
		Params: LUTParams{
			DynamicRange:    DR400,
			Temperature:     5800,
			WBRed:           -3,
			WBBlue:          -3,
			Highlight:       1.5,
			Shadow:          1.0,
			Color:           3.0,
			Sharpness:       -2.0,
			Clarity:         -2.0,
			NoiseReduction:  -4.0,
			GrainStrength:   StrengthWeak,
			GrainSize:       GrainSizeLarge,
			ColorChrome:     StrengthWeak,
			ColorChromeBlue: StrengthWeak,
			ExposureComp:    0.0,
		},
	},
	"NEG": {
		Name:        "Reala Ace",
		Description: "胶片模拟：富士负片",
		Params: LUTParams{
			DynamicRange:    DR400,
			Temperature:     5000,
			WBRed:           0,
			WBBlue:          -2,
			Highlight:       -1.0,
			Shadow:          -0.5,
			Color:           2.0,
			Sharpness:       -1.0,
			Clarity:         -2.0,
			NoiseReduction:  -4.0,
			GrainStrength:   StrengthWeak,
			GrainSize:       GrainSizeSmall,
			ColorChrome:     StrengthStrong,
			ColorChromeBlue: StrengthOff,
			ExposureComp:    0.3,
		},
	},
	"NCG": {
		Name:        "NC Green",
		Description: "胶片绿",
		Params: LUTParams{
			DynamicRange:    DR200,
			Temperature:     4900,
			WBRed:           -5,
			WBBlue:          -3,
			Highlight:       -1.0,
			Shadow:          0,
			Color:           1.0,
			Sharpness:       -1.0,
			Clarity:         -2.0,
			NoiseReduction:  -4.0,
			GrainStrength:   StrengthStrong,
			GrainSize:       GrainSizeSmall,
			ColorChrome:     StrengthStrong,
			ColorChromeBlue: StrengthOff,
			ExposureComp:    0.3,
		},
	},
	"VV": {
		Name:        "Velvia",
		Description: "高饱和度胶片模拟",
		Params: LUTParams{
			DynamicRange:    DR200,
			Temperature:     5500,
			WBRed:           0,
			WBBlue:          0,
			Highlight:       -0.5,
			Shadow:          -0.5,
			Color:           4.0,
			Saturation:      20.0,
			Sharpness:       2.0,
			Clarity:         1.0,
			NoiseReduction:  0.0,
			GrainStrength:   StrengthOff,
			GrainSize:       GrainSizeSmall,
			ColorChrome:     StrengthStrong,
			ColorChromeBlue: StrengthOff,
			ExposureComp:    0.0,
		},
	},
	"VV2": {
		Name:        "Velvia",
		Description: "富士 Velvia 胶片模拟",
		Params: LUTParams{
			DynamicRange:    DR400,
			Temperature:     6100,
			WBRed:           0,
			WBBlue:          2,
			Highlight:       -2,
			Shadow:          -2,
			Saturation:      20.0,
			Color:           4,
			Sharpness:       -2,
			Clarity:         0.0,
			NoiseReduction:  4,
			GrainStrength:   StrengthWeak,
			GrainSize:       GrainSizeSmall,
			ColorChrome:     StrengthOff,
			ColorChromeBlue: StrengthStrong,
			ExposureComp:    0.5,
		},
	},
}

// GetLUT 获取预设 LUT
func GetLUT(name string) (*LUT, error) {
	lut, ok := PresetLUTs[name]
	if !ok {
		return nil, fmt.Errorf("未找到 LUT 模板: %s\n可用模板: %s", name, listAvailableLUTs())
	}
	return &lut, nil
}

// listAvailableLUTs 列出所有可用的 LUT
func listAvailableLUTs() string {
	names := make([]string, 0, len(PresetLUTs))
	for name := range PresetLUTs {
		names = append(names, name)
	}
	result := ""
	for i, name := range names {
		if i > 0 {
			result += ", "
		}
		result += name
	}
	return result
}

// ApplyLUT 应用 LUT 滤镜到图像
func ApplyLUT(img image.Image, lut *LUT) image.Image {
	result := img
	params := lut.Params

	// 1. 动态范围处理（DR400 增加高光保护）
	if params.DynamicRange == DR400 {
		result = applyDynamicRange(result, 400)
	} else if params.DynamicRange == DR200 {
		result = applyDynamicRange(result, 200)
	}

	// 2. 白平衡调整
	if params.Temperature != 0 && params.Temperature != 5500 {
		result = applyTemperature(result, params.Temperature)
	}
	if params.WBRed != 0 || params.WBBlue != 0 {
		result = applyWBShift(result, params.WBRed, params.WBBlue)
	}

	// 3. 色调曲线（高光和阴影）
	if params.Highlight != 0 || params.Shadow != 0 {
		result = applyToneCurve(result, params.Highlight, params.Shadow)
	}

	// 4. 色彩调整
	if params.Color != 0 {
		result = imaging.AdjustSaturation(result, params.Color*10)
	}
	if params.Saturation != 0 {
		result = imaging.AdjustSaturation(result, params.Saturation)
	}

	// 5. 清晰度调整
	if params.Clarity != 0 {
		result = applyClarity(result, params.Clarity)
	}

	// 6. 锐度调整
	if params.Sharpness != 0 {
		sharpness := params.Sharpness * 0.5 // 转换为合适的范围
		if sharpness > 0 {
			result = imaging.Sharpen(result, sharpness)
		} else {
			result = applyBlur(result, -sharpness)
		}
	}

	// 7. 降噪
	if params.NoiseReduction < 0 {
		result = applyNoiseReduction(result, -params.NoiseReduction)
	}

	// 8. 颗粒效果
	if params.GrainStrength != StrengthOff {
		result = applyGrain(result, params.GrainStrength, params.GrainSize)
	}

	// 9. 色彩增强
	if params.ColorChrome != StrengthOff {
		result = applyColorChrome(result, params.ColorChrome)
	}
	if params.ColorChromeBlue != StrengthOff {
		result = applyColorChromeBlue(result, params.ColorChromeBlue)
	}

	// 10. 曝光补偿
	if params.ExposureComp != 0 {
		result = imaging.AdjustBrightness(result, params.ExposureComp*50)
	}

	return result
}

// applyDynamicRange 应用动态范围
func applyDynamicRange(img image.Image, dr int) image.Image {
	bounds := img.Bounds()
	dst := image.NewRGBA(bounds)

	// DR400/DR200 通过压缩高光来保护细节
	compression := float64(dr) / 100.0

	for y := bounds.Min.Y; y < bounds.Max.Y; y++ {
		for x := bounds.Min.X; x < bounds.Max.X; x++ {
			oldColor := color.RGBAModel.Convert(img.At(x, y)).(color.RGBA)

			r := float64(oldColor.R)
			g := float64(oldColor.G)
			b := float64(oldColor.B)

			// 压缩高光区域
			if r > 200 {
				r = 200 + (r-200)*(1.0/compression)
			}
			if g > 200 {
				g = 200 + (g-200)*(1.0/compression)
			}
			if b > 200 {
				b = 200 + (b-200)*(1.0/compression)
			}

			dst.Set(x, y, color.RGBA{
				R: uint8(clamp(r)),
				G: uint8(clamp(g)),
				B: uint8(clamp(b)),
				A: oldColor.A,
			})
		}
	}

	return dst
}

// applyWBShift 应用白平衡偏移
func applyWBShift(img image.Image, redShift, blueShift int) image.Image {
	bounds := img.Bounds()
	dst := image.NewRGBA(bounds)

	redFactor := 1.0 + float64(redShift)*0.02
	blueFactor := 1.0 + float64(blueShift)*0.02

	for y := bounds.Min.Y; y < bounds.Max.Y; y++ {
		for x := bounds.Min.X; x < bounds.Max.X; x++ {
			oldColor := color.RGBAModel.Convert(img.At(x, y)).(color.RGBA)

			r := clamp(float64(oldColor.R) * redFactor)
			g := float64(oldColor.G)
			b := clamp(float64(oldColor.B) * blueFactor)

			dst.Set(x, y, color.RGBA{
				R: uint8(r),
				G: uint8(g),
				B: uint8(b),
				A: oldColor.A,
			})
		}
	}

	return dst
}

// applyToneCurve 应用色调曲线（高光和阴影）
func applyToneCurve(img image.Image, highlight, shadow float64) image.Image {
	bounds := img.Bounds()
	dst := image.NewRGBA(bounds)

	for y := bounds.Min.Y; y < bounds.Max.Y; y++ {
		for x := bounds.Min.X; x < bounds.Max.X; x++ {
			oldColor := color.RGBAModel.Convert(img.At(x, y)).(color.RGBA)

			r := float64(oldColor.R)
			g := float64(oldColor.G)
			b := float64(oldColor.B)

			// 高光调整
			if highlight > 0 {
				// 压缩高光
				if r > 180 {
					r = 180 + (r-180)*(1.0/(1.0+highlight*0.1))
				}
				if g > 180 {
					g = 180 + (g-180)*(1.0/(1.0+highlight*0.1))
				}
				if b > 180 {
					b = 180 + (b-180)*(1.0/(1.0+highlight*0.1))
				}
			} else if highlight < 0 {
				// 提升高光
				if r > 180 {
					r = clamp(r + (-highlight)*5)
				}
				if g > 180 {
					g = clamp(g + (-highlight)*5)
				}
				if b > 180 {
					b = clamp(b + (-highlight)*5)
				}
			}

			// 阴影调整
			if shadow > 0 {
				// 提亮阴影
				if r < 80 {
					r = clamp(r + shadow*8)
				}
				if g < 80 {
					g = clamp(g + shadow*8)
				}
				if b < 80 {
					b = clamp(b + shadow*8)
				}
			} else if shadow < 0 {
				// 压暗阴影
				if r < 80 {
					r = clamp(r * (1.0 + shadow*0.1))
				}
				if g < 80 {
					g = clamp(g * (1.0 + shadow*0.1))
				}
				if b < 80 {
					b = clamp(b * (1.0 + shadow*0.1))
				}
			}

			dst.Set(x, y, color.RGBA{
				R: uint8(r),
				G: uint8(g),
				B: uint8(b),
				A: oldColor.A,
			})
		}
	}

	return dst
}

// applyClarity 应用清晰度调整
func applyClarity(img image.Image, clarity float64) image.Image {
	if clarity > 0 {
		// 增加清晰度（类似锐化但更自然）
		return imaging.Sharpen(img, clarity*0.3)
	} else if clarity < 0 {
		// 降低清晰度（轻微模糊）
		return applyBlur(img, -clarity*0.2)
	}
	return img
}

// applyBlur 应用模糊
func applyBlur(img image.Image, amount float64) image.Image {
	// 使用简单的盒式模糊
	radius := int(amount)
	if radius < 1 {
		radius = 1
	}
	if radius > 5 {
		radius = 5
	}
	return imaging.Blur(img, float64(radius))
}

// applyNoiseReduction 应用降噪
func applyNoiseReduction(img image.Image, strength float64) image.Image {
	// 使用轻微模糊来模拟降噪
	radius := strength * 0.3
	if radius < 0.5 {
		radius = 0.5
	}
	return imaging.Blur(img, radius)
}

// applyGrain 应用颗粒效果
func applyGrain(img image.Image, strength, size string) image.Image {
	// 颗粒效果需要随机噪声，这里简化处理
	// 实际实现可以使用更复杂的算法
	bounds := img.Bounds()
	dst := image.NewRGBA(bounds)

	grainAmount := 0.0
	if strength == StrengthWeak {
		grainAmount = 2.0
	} else if strength == StrengthStrong {
		grainAmount = 5.0
	}

	// 简化：添加轻微噪声
	for y := bounds.Min.Y; y < bounds.Max.Y; y++ {
		for x := bounds.Min.X; x < bounds.Max.X; x++ {
			oldColor := color.RGBAModel.Convert(img.At(x, y)).(color.RGBA)

			// 添加随机噪声（简化版本）
			noise := (float64((x+y)%10) - 5) * grainAmount * 0.1

			r := clamp(float64(oldColor.R) + noise)
			g := clamp(float64(oldColor.G) + noise)
			b := clamp(float64(oldColor.B) + noise)

			dst.Set(x, y, color.RGBA{
				R: uint8(r),
				G: uint8(g),
				B: uint8(b),
				A: oldColor.A,
			})
		}
	}

	return dst
}

// applyColorChrome 应用色彩增强
func applyColorChrome(img image.Image, strength string) image.Image {
	// 增强色彩饱和度，特别是中间调
	bounds := img.Bounds()
	dst := image.NewRGBA(bounds)

	factor := 0.0
	if strength == StrengthWeak {
		factor = 0.15
	} else if strength == StrengthStrong {
		factor = 0.3
	}

	for y := bounds.Min.Y; y < bounds.Max.Y; y++ {
		for x := bounds.Min.X; x < bounds.Max.X; x++ {
			oldColor := color.RGBAModel.Convert(img.At(x, y)).(color.RGBA)

			r := float64(oldColor.R)
			g := float64(oldColor.G)
			b := float64(oldColor.B)

			// 增强中间调的饱和度
			gray := (r + g + b) / 3
			if gray > 50 && gray < 200 {
				r = clamp(gray + (r-gray)*(1+factor))
				g = clamp(gray + (g-gray)*(1+factor))
				b = clamp(gray + (b-gray)*(1+factor))
			}

			dst.Set(x, y, color.RGBA{
				R: uint8(r),
				G: uint8(g),
				B: uint8(b),
				A: oldColor.A,
			})
		}
	}

	return dst
}

// applyColorChromeBlue 应用蓝色增强
func applyColorChromeBlue(img image.Image, strength string) image.Image {
	bounds := img.Bounds()
	dst := image.NewRGBA(bounds)

	factor := 0.0
	if strength == StrengthWeak {
		factor = 0.1
	} else if strength == StrengthStrong {
		factor = 0.2
	}

	for y := bounds.Min.Y; y < bounds.Max.Y; y++ {
		for x := bounds.Min.X; x < bounds.Max.X; x++ {
			oldColor := color.RGBAModel.Convert(img.At(x, y)).(color.RGBA)

			r := float64(oldColor.R)
			g := float64(oldColor.G)
			b := float64(oldColor.B)

			// 增强蓝色通道
			if b > 100 {
				b = clamp(b * (1 + factor))
			}

			dst.Set(x, y, color.RGBA{
				R: uint8(r),
				G: uint8(g),
				B: uint8(b),
				A: oldColor.A,
			})
		}
	}

	return dst
}
