import React, { useState, useEffect } from 'react';
import { ChevronRight, ShieldCheck, Truck, Store, Sparkles } from 'lucide-react';
import { useMarketplace } from '../lib/marketplaceStore';
import { BannerTheme } from '../types/marketplace';

interface BannerSliderProps {
  onRegisterSellerClick: () => void;
  onExploreDealsClick: (categorySlug?: string) => void;
}

const THEME_CLASSES: Record<BannerTheme, { bg: string; accent: string }> = {
  blue: {
    bg: 'from-[#1e3a8a] via-[#1d4ed8] to-[#1e3a8a]',
    accent: 'bg-[#f97316]',
  },
  orange: {
    bg: 'from-[#ea580c] via-[#f97316] to-[#c2410c]',
    accent: 'bg-[#1e3a8a]',
  },
  dark: {
    bg: 'from-[#0f172a] via-[#1e293b] to-[#1e3a8a]',
    accent: 'bg-emerald-600',
  },
  emerald: {
    bg: 'from-emerald-800 via-emerald-700 to-teal-800',
    accent: 'bg-[#f97316]',
  },
};

export const BannerSlider: React.FC<BannerSliderProps> = ({
  onRegisterSellerClick,
  onExploreDealsClick,
}) => {
  const { banners } = useMarketplace();
  const [currentSlide, setCurrentSlide] = useState(0);

  const activeDbBanners = banners.filter((b) => b.isActive);

  const fallbackBanners = [
    {
      id: 'default-1',
      tag: 'SARVEX MARKETPLACE',
      title: 'Discover Products Across Categories',
      subtitle: 'Browse verified seller listings across electronics, fashion, home & essentials.',
      featureText: 'Cash on Delivery available at checkout for signed-in buyers.',
      ctaText: 'Shop Products',
      ctaAction: 'explore' as const,
      ctaCategory: undefined,
      theme: 'blue' as BannerTheme,
    },
    {
      id: 'default-2',
      tag: 'SELLER ONBOARDING',
      title: 'Start Selling on SARVEX India',
      subtitle: 'Apply for a seller store with KYC verification. Listing opens after admin approval.',
      featureText: 'Seller applications are reviewed by platform administrators.',
      ctaText: 'Register as Seller',
      ctaAction: 'register_seller' as const,
      ctaCategory: undefined,
      theme: 'orange' as BannerTheme,
    },
  ];

  const slides = activeDbBanners.length > 0 ? activeDbBanners : fallbackBanners;

  useEffect(() => {
    if (currentSlide >= slides.length) setCurrentSlide(0);
  }, [slides.length, currentSlide]);

  useEffect(() => {
    if (slides.length <= 1) return;
    const timer = setInterval(() => {
      setCurrentSlide((prev) => (prev + 1) % slides.length);
    }, 4500);
    return () => clearInterval(timer);
  }, [slides.length]);

  const handleBannerAction = (action: string, category?: string) => {
    if (action === 'register_seller') {
      onRegisterSellerClick();
    } else if (action === 'category' && category) {
      onExploreDealsClick(category);
    } else {
      onExploreDealsClick();
    }
  };

  return (
    <div className="relative overflow-hidden mx-3 mt-3 rounded-2xl shadow-md">
      <div
        className="flex transition-transform duration-500 ease-out"
        style={{ transform: `translateX(-${currentSlide * 100}%)` }}
      >
        {slides.map((banner) => {
          const themeStyle = THEME_CLASSES[banner.theme] || THEME_CLASSES.blue;
          const Icon =
            banner.ctaAction === 'register_seller'
              ? Store
              : banner.theme === 'dark'
              ? ShieldCheck
              : banner.theme === 'emerald'
              ? Sparkles
              : Truck;

          return (
            <div
              key={banner.id}
              className={`min-w-full bg-gradient-to-r ${themeStyle.bg} text-white p-4 sm:p-6 flex flex-col justify-between`}
            >
              <div>
                <span
                  className={`inline-block ${themeStyle.accent} text-white text-[10px] font-black uppercase tracking-wider px-2 py-0.5 rounded-full mb-2`}
                >
                  {banner.tag}
                </span>
                <h2 className="text-lg sm:text-2xl font-black tracking-tight leading-tight mb-1 text-white">
                  {banner.title}
                </h2>
                <p className="text-xs sm:text-sm text-blue-100/90 font-normal max-w-sm mb-3">
                  {banner.subtitle}
                </p>
              </div>

              <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-2.5 pt-2 border-t border-white/15">
                <div className="flex items-center gap-1.5 text-xs text-white/90">
                  <Icon size={16} className="text-amber-300 shrink-0" />
                  <span className="text-[11px] sm:text-xs font-medium">
                    {banner.featureText || 'Verified SARVEX India Marketplace'}
                  </span>
                </div>
                <button
                  onClick={() => handleBannerAction(banner.ctaAction, banner.ctaCategory)}
                  className="self-start sm:self-auto px-3.5 py-1.5 bg-white text-gray-900 font-bold text-xs rounded-lg shadow hover:bg-gray-100 transition tap-effect flex items-center gap-1"
                >
                  <span>{banner.ctaText}</span>
                  <ChevronRight size={14} />
                </button>
              </div>
            </div>
          );
        })}
      </div>

      {slides.length > 1 && (
        <div className="absolute bottom-2 right-3 flex items-center gap-1.5">
          {slides.map((_, idx) => (
            <button
              key={idx}
              onClick={() => setCurrentSlide(idx)}
              className={`h-1.5 rounded-full transition-all ${
                currentSlide === idx ? 'w-5 bg-white' : 'w-1.5 bg-white/40'
              }`}
              aria-label={`Go to slide ${idx + 1}`}
            />
          ))}
        </div>
      )}
    </div>
  );
};
