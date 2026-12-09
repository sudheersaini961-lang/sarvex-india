import React, { useEffect, useMemo, useRef, useState } from 'react';
import { Header } from './components/Header';
import { BottomNav, NavigationTab } from './components/BottomNav';
import { BannerSlider } from './components/BannerSlider';
import { CategoryChips } from './components/CategoryChips';
import { ProductCard } from './components/ProductCard';
import { ProductDetailModal } from './components/ProductDetailModal';
import { CartDrawer } from './components/CartDrawer';
import { CheckoutModal } from './components/CheckoutModal';
import { OrderTrackingModal } from './components/OrderTrackingModal';
import { WishlistModal } from './components/WishlistModal';
import { SupabaseConnectModal } from './components/SupabaseConnectModal';
import { AuthModal } from './components/AuthModal';
import { SellerPortal } from './components/SellerPortal';
import { AdminDashboard } from './components/AdminDashboard';
import { DatabaseSettingsCard } from './components/DatabaseSettingsCard';
import { useMarketplace } from './lib/marketplaceStore';
import { Product, Order, CustomerAddress } from './types/marketplace';
import {
  ShieldCheck,
  Truck,
  RotateCcw,
  Package,
  ChevronRight,
  Download,
  Store,
  Layers,
  PhoneCall,
  Heart,
  MapPin,
  Plus,
  Trash2,
  Edit3,
  RefreshCw,
  WifiOff,
  AlertCircle,
  X,
  ArrowUpDown,
  Loader2,
  UserCheck
} from 'lucide-react';

type SortOption = 'featured' | 'price_asc' | 'price_desc' | 'rating_desc' | 'discount_desc';

const INDIAN_STATES = [
  'Andhra Pradesh', 'Arunachal Pradesh', 'Assam', 'Bihar', 'Chhattisgarh',
  'Delhi', 'Goa', 'Gujarat', 'Haryana', 'Himachal Pradesh', 'Jammu and Kashmir',
  'Jharkhand', 'Karnataka', 'Kerala', 'Madhya Pradesh', 'Maharashtra', 'Manipur',
  'Meghalaya', 'Mizoram', 'Nagaland', 'Odisha', 'Punjab', 'Rajasthan', 'Sikkim',
  'Tamil Nadu', 'Telangana', 'Tripura', 'Uttar Pradesh', 'Uttarakhand', 'West Bengal'
];

export default function App() {
  const {
    filteredProducts,
    categories,
    selectedCategory,
    setSelectedCategory,
    orders,
    wishlistIds,
    addresses,
    activeRole,
    setActiveRole,
    currentUser,
    searchQuery,
    setSearchQuery,
    addToCart,
    isLoading,
    syncError,
    roleNotice,
    clearRoleNotice,
    refreshMarketplace,
    updateCustomerProfile,
    saveCustomerAddress,
    deleteCustomerAddress,
    marketplaceWritesEnabled,
  } = useMarketplace();

  const writesBlocked = !marketplaceWritesEnabled;
  const [actionBannerError, setActionBannerError] = useState<string | null>(null);

  // Navigation tab state
  const [activeTab, setActiveTab] = useState<NavigationTab>('home');

  // Sort & availability filter state
  const [sortBy, setSortBy] = useState<SortOption>('featured');
  const [inStockOnly, setInStockOnly] = useState(false);

  // Network offline awareness (helpful for Android WebView)
  const [isOffline, setIsOffline] = useState(
    typeof navigator !== 'undefined' ? !navigator.onLine : false
  );

  // Modals state
  const [selectedProduct, setSelectedProduct] = useState<Product | null>(null);
  const [isCartOpen, setIsCartOpen] = useState(false);
  const [isCheckoutOpen, setIsCheckoutOpen] = useState(false);
  const [isWishlistOpen, setIsWishlistOpen] = useState(false);
  const [isSupabaseModalOpen, setIsSupabaseModalOpen] = useState(false);
  const [isAuthModalOpen, setIsAuthModalOpen] = useState(false);
  const [trackedOrder, setTrackedOrder] = useState<Order | null>(null);

  // Account tab: Profile editor & Address manager state
  const [showProfileForm, setShowProfileForm] = useState(false);
  const [profName, setProfName] = useState('');
  const [profPhone, setProfPhone] = useState('');
  const [profCity, setProfCity] = useState('');
  const [profState, setProfState] = useState('Maharashtra');
  const [profPincode, setProfPincode] = useState('');
  const [profAddress, setProfAddress] = useState('');
  const [profileFeedback, setProfileFeedback] = useState('');
  const [savingProfile, setSavingProfile] = useState(false);

  const [showAddrForm, setShowAddrForm] = useState(false);
  const [editAddrId, setEditAddrId] = useState<string | undefined>(undefined);
  const [addrLabel, setAddrLabel] = useState('Home');
  const [addrName, setAddrName] = useState('');
  const [addrPhone, setAddrPhone] = useState('');
  const [addrLine, setAddrLine] = useState('');
  const [addrCity, setAddrCity] = useState('');
  const [addrState, setAddrState] = useState('Maharashtra');
  const [addrPincode, setAddrPincode] = useState('');
  const [addrDefault, setAddrDefault] = useState(true);
  const [addrFeedback, setAddrFeedback] = useState('');
  const [savingAddr, setSavingAddr] = useState(false);

  // Sync profile inputs when opening profile form
  useEffect(() => {
    if (currentUser && showProfileForm) {
      setProfName(currentUser.fullName || '');
      setProfPhone(currentUser.phone || '');
      setProfCity(currentUser.city || '');
      setProfState(currentUser.state || 'Maharashtra');
      setProfPincode(currentUser.pincode || '');
      setProfAddress(currentUser.address || '');
    }
  }, [currentUser, showProfileForm]);

  // Network listeners
  useEffect(() => {
    const goOnline = () => {
      setIsOffline(false);
      void refreshMarketplace();
    };
    const goOffline = () => setIsOffline(true);
    window.addEventListener('online', goOnline);
    window.addEventListener('offline', goOffline);
    return () => {
      window.removeEventListener('online', goOnline);
      window.removeEventListener('offline', goOffline);
    };
  }, []);

  // Android Hardware Back Button support via browser history state inside Capacitor WebView
  const hasOverlayOpen = Boolean(
    trackedOrder ||
      isCheckoutOpen ||
      isCartOpen ||
      isWishlistOpen ||
      isSupabaseModalOpen ||
      isAuthModalOpen ||
      selectedProduct
  );
  const isDeepState = hasOverlayOpen || activeTab !== 'home';
  const pushedHistoryRef = useRef(false);

  useEffect(() => {
    if (isDeepState && !pushedHistoryRef.current) {
      window.history.pushState({ sarvexBackGuard: true }, '');
      pushedHistoryRef.current = true;
    } else if (!isDeepState) {
      pushedHistoryRef.current = false;
    }
  }, [isDeepState]);

  useEffect(() => {
    const handlePopState = () => {
      pushedHistoryRef.current = false;
      if (trackedOrder) {
        setTrackedOrder(null);
      } else if (isCheckoutOpen) {
        setIsCheckoutOpen(false);
      } else if (isCartOpen) {
        setIsCartOpen(false);
      } else if (isWishlistOpen) {
        setIsWishlistOpen(false);
      } else if (isAuthModalOpen) {
        setIsAuthModalOpen(false);
      } else if (isSupabaseModalOpen) {
        setIsSupabaseModalOpen(false);
      } else if (selectedProduct) {
        setSelectedProduct(null);
      } else if (activeTab !== 'home') {
        setActiveTab('home');
        setActiveRole('customer');
      }
    };
    window.addEventListener('popstate', handlePopState);
    return () => window.removeEventListener('popstate', handlePopState);
  }, [
    trackedOrder,
    isCheckoutOpen,
    isCartOpen,
    isWishlistOpen,
    isAuthModalOpen,
    isSupabaseModalOpen,
    selectedProduct,
    activeTab,
  ]);

  // Sorted & availability-filtered feed
  const displayProducts = useMemo(() => {
    let list = inStockOnly
      ? filteredProducts.filter((p) => p.stock > 0)
      : [...filteredProducts];

    switch (sortBy) {
      case 'price_asc':
        list.sort((a, b) => a.price - b.price);
        break;
      case 'price_desc':
        list.sort((a, b) => b.price - a.price);
        break;
      case 'rating_desc':
        list.sort((a, b) => b.rating - a.rating || b.ratingCount - a.ratingCount);
        break;
      case 'discount_desc':
        list.sort((a, b) => {
          const discA = a.mrp > a.price ? (a.mrp - a.price) / a.mrp : 0;
          const discB = b.mrp > b.price ? (b.mrp - b.price) / b.mrp : 0;
          return discB - discA;
        });
        break;
      case 'featured':
      default:
        list.sort((a, b) => Number(Boolean(b.isFeatured)) - Number(Boolean(a.isFeatured)));
        break;
    }
    return list;
  }, [filteredProducts, sortBy, inStockOnly]);

  // Buy Now adds item to cart before opening checkout
  const handleBuyNow = async (product: Product) => {
    setActionBannerError(null);
    try {
      await addToCart(product, 1);
      setSelectedProduct(null);
      setIsCheckoutOpen(true);
    } catch (err: any) {
      setActionBannerError(err?.message || 'Unable to initiate COD checkout.');
    }
  };

  const handleOrderSuccess = (order: Order) => {
    setTrackedOrder(order);
  };

  const handleSaveProfileSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setProfileFeedback('');
    setSavingProfile(true);
    try {
      await updateCustomerProfile({
        fullName: profName,
        phone: profPhone,
        city: profCity,
        state: profState,
        pincode: profPincode,
        address: profAddress,
      });
      setProfileFeedback('Profile updated in Supabase.');
      setShowProfileForm(false);
    } catch (err: any) {
      setProfileFeedback(err?.message || 'Unable to save profile.');
    } finally {
      setSavingProfile(false);
    }
  };

  const openAddressEditor = (addr?: CustomerAddress) => {
    setAddrFeedback('');
    if (addr) {
      setEditAddrId(addr.id);
      setAddrLabel(addr.label);
      setAddrName(addr.fullName);
      setAddrPhone(addr.phone);
      setAddrLine(addr.addressLine);
      setAddrCity(addr.city);
      setAddrState(addr.state);
      setAddrPincode(addr.pincode);
      setAddrDefault(addr.isDefault);
    } else {
      setEditAddrId(undefined);
      setAddrLabel('Home');
      setAddrName(currentUser?.fullName || '');
      setAddrPhone(currentUser?.phone || '');
      setAddrLine('');
      setAddrCity(currentUser?.city || '');
      setAddrState(currentUser?.state || 'Maharashtra');
      setAddrPincode(currentUser?.pincode || '');
      setAddrDefault(addresses.length === 0);
    }
    setShowAddrForm(true);
  };

  const handleSaveAddressSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setAddrFeedback('');
    setSavingAddr(true);
    try {
      await saveCustomerAddress({
        id: editAddrId,
        label: addrLabel,
        fullName: addrName,
        phone: addrPhone,
        addressLine: addrLine,
        city: addrCity,
        state: addrState,
        pincode: addrPincode,
        isDefault: addrDefault,
      });
      setShowAddrForm(false);
      setEditAddrId(undefined);
    } catch (err: any) {
      setAddrFeedback(err?.message || 'Unable to save address.');
    } finally {
      setSavingAddr(false);
    }
  };

  return (
    <div className="min-h-screen bg-[#f1f5f9] text-gray-900 flex justify-center selection:bg-orange-200">
      {/* Mobile Shell Frame */}
      <div className="w-full max-w-md min-h-screen bg-white flex flex-col shadow-xl relative border-x border-gray-200/80">
        {/* Android Marketplace Header */}
        <Header
          onOpenCart={() => setIsCartOpen(true)}
          onOpenWishlist={() => setIsWishlistOpen(true)}
          onOpenSupabaseModal={() => setIsSupabaseModalOpen(true)}
          onOpenAuthModal={() => setIsAuthModalOpen(true)}
        />

        {/* Global Status Banners (Offline / Role Notice / Sync Error) */}
        {isOffline && (
          <div className="bg-amber-900 text-amber-100 px-3 py-2 text-[11px] font-bold flex items-center gap-2">
            <WifiOff size={14} className="shrink-0" />
            <span>You appear offline. Reconnect to load live catalog and place COD orders.</span>
          </div>
        )}

        {roleNotice && (
          <div className="bg-red-50 border-b border-red-200 text-red-800 px-3 py-2 text-[11px] font-bold flex items-center justify-between gap-2">
            <span className="flex items-center gap-1.5">
              <AlertCircle size={14} className="shrink-0" />
              {roleNotice}
            </span>
            <button onClick={clearRoleNotice} aria-label="Dismiss notice">
              <X size={14} />
            </button>
          </div>
        )}

        {syncError && (
          <div className="bg-amber-50 border-b border-amber-200 text-amber-900 px-3 py-2 text-[11px] flex items-center justify-between gap-2">
            <span className="truncate font-medium">Sync issue: {syncError}</span>
            <button
              onClick={() => void refreshMarketplace()}
              className="px-2 py-0.5 bg-amber-200 hover:bg-amber-300 rounded font-bold shrink-0 flex items-center gap-1"
            >
              <RefreshCw size={11} /> Retry
            </button>
          </div>
        )}

        {writesBlocked && (
          <div className="bg-amber-50 border-b border-amber-200 text-amber-900 px-3 py-2 text-[11px] font-bold flex items-center gap-2">
            <AlertCircle size={14} className="shrink-0 text-amber-700" />
            <span>Marketplace writes are currently paused for verification. Browsing and order tracking remain available.</span>
          </div>
        )}

        {actionBannerError && (
          <div className="bg-red-50 border-b border-red-200 text-red-800 px-3 py-2 text-[11px] font-bold flex items-center justify-between gap-2">
            <span className="flex items-center gap-1.5">
              <AlertCircle size={14} className="shrink-0" />
              {actionBannerError}
            </span>
            <button onClick={() => setActionBannerError(null)} aria-label="Dismiss error">
              <X size={14} />
            </button>
          </div>
        )}

        {/* View Switcher based on Active Tab or Role */}
        <main className="flex-1 pb-16">
          {/* 1. SELLER PORTAL TAB */}
          {(activeTab === 'sell' || activeRole === 'seller') ? (
            <SellerPortal />
          ) : activeTab === 'admin' || activeRole === 'admin' ? (
            /* 2. ADMIN DASHBOARD TAB */
            <AdminDashboard
              onOpenSupabaseModal={() => setIsSupabaseModalOpen(true)}
              onViewOrder={(order) => setTrackedOrder(order)}
            />
          ) : activeTab === 'categories' ? (
            /* 3. CATEGORIES TAB */
            <div className="p-3 space-y-3">
              <div className="flex items-center justify-between pb-1">
                <h2 className="text-sm font-black text-gray-900 uppercase tracking-wider flex items-center gap-1.5">
                  <Layers size={16} className="text-[#1e3a8a]" /> All Marketplace Categories
                </h2>
                <span className="text-xs text-gray-500 font-semibold">{categories.length} Departments</span>
              </div>

              <div className="grid grid-cols-2 gap-2.5">
                {categories.map((cat) => (
                  <div
                    key={cat.id}
                    onClick={() => {
                      setSelectedCategory(cat.slug);
                      setActiveTab('home');
                    }}
                    className="bg-white border border-gray-200 rounded-xl overflow-hidden shadow-xs hover:shadow-md transition tap-effect cursor-pointer group"
                  >
                    <div className="aspect-4/3 w-full bg-gray-100 overflow-hidden relative">
                      {cat.imageUrl ? (
                        <img
                          src={cat.imageUrl}
                          alt={cat.name}
                          className="w-full h-full object-cover group-hover:scale-105 transition-transform duration-300"
                        />
                      ) : (
                        <div className="w-full h-full flex items-center justify-center text-gray-400">
                          <Layers size={28} />
                        </div>
                      )}
                      <div className="absolute inset-0 bg-gradient-to-t from-black/60 to-transparent flex items-end p-2.5">
                        <span className="text-[10px] text-white font-bold bg-[#f97316] px-1.5 py-0.5 rounded">
                          {cat.itemCount} {cat.itemCount === 1 ? 'Product' : 'Products'}
                        </span>
                      </div>
                    </div>
                    <div className="p-2.5">
                      <h3 className="font-bold text-xs text-gray-900 group-hover:text-[#1e3a8a] transition">
                        {cat.name}
                      </h3>
                      <p className="text-[10px] text-gray-500 mt-0.5 flex items-center justify-between">
                        <span>Explore</span>
                        <ChevronRight size={12} />
                      </p>
                    </div>
                  </div>
                ))}
              </div>
            </div>
          ) : activeTab === 'orders' ? (
            /* 4. MY ORDERS TAB */
            <div className="p-3 space-y-3">
              <div className="flex items-center justify-between pb-1">
                <h2 className="text-sm font-black text-gray-900 uppercase tracking-wider flex items-center gap-1.5">
                  <Package size={16} className="text-[#1e3a8a]" /> My Orders & Deliveries
                </h2>
                <span className="text-xs text-gray-500 font-bold">{orders.length} Orders</span>
              </div>

              {orders.length === 0 ? (
                <div className="text-center py-16 px-4 bg-white rounded-xl border border-gray-200">
                  <Package size={36} className="mx-auto text-gray-300 mb-2" />
                  <h3 className="font-bold text-sm text-gray-800">No Orders Placed Yet</h3>
                  <p className="text-xs text-gray-500 max-w-xs mx-auto mb-4">
                    {currentUser
                      ? 'Browse marketplace products and place a Cash on Delivery order.'
                      : 'Sign in and connect Supabase to view and track your orders.'}
                  </p>
                  <button
                    onClick={() => setActiveTab('home')}
                    className="px-4 py-2 bg-[#1e3a8a] text-white text-xs font-bold rounded-xl shadow"
                  >
                    Start Shopping
                  </button>
                </div>
              ) : (
                <div className="space-y-3">
                  {orders.map((ord) => (
                    <div
                      key={ord.id}
                      className="bg-white border border-gray-200 rounded-xl p-3.5 space-y-2.5 shadow-xs"
                    >
                      <div className="flex items-start justify-between">
                        <div>
                          <div className="flex items-center gap-2">
                            <span className="font-mono font-bold text-xs text-[#1e3a8a]">
                              #{ord.id}
                            </span>
                            <span
                              className={`text-[10px] font-bold px-2 py-0.5 rounded-full capitalize border ${
                                ord.status === 'cancelled'
                                  ? 'bg-red-50 text-red-700 border-red-200'
                                  : 'bg-emerald-50 text-emerald-800 border-emerald-200'
                              }`}
                            >
                              {ord.status.replace(/_/g, ' ')}
                            </span>
                          </div>
                          <p className="text-[10px] text-gray-400 mt-0.5">
                            Placed on{' '}
                            {new Date(ord.createdAt).toLocaleDateString('en-IN', {
                              day: 'numeric',
                              month: 'short',
                              year: 'numeric',
                            })}
                          </p>
                        </div>
                        <div className="text-right">
                          <span className="text-xs font-black text-gray-900 block">
                            COD Due: ₹{(ord.activeTotalAmount ?? (ord.status === 'cancelled' ? 0 : ord.totalAmount)).toLocaleString('en-IN')}
                          </span>
                          {(ord.cancelledAmount ?? 0) > 0 && (
                            <span className="text-[10px] text-gray-500 block">
                              Orig: ₹{ord.totalAmount.toLocaleString('en-IN')}
                            </span>
                          )}
                          {ord.financialReconciliationStatus === 'quarantined_legacy_mismatch' ? (
                            <span className="text-[10px] text-amber-700 font-bold">Quarantined Review</span>
                          ) : (
                            <span className="text-[10px] text-emerald-700 font-bold">
                              Cash on Delivery
                            </span>
                          )}
                        </div>
                      </div>

                      {/* Items Preview */}
                      <div className="flex items-center gap-2 overflow-x-auto no-scrollbar py-1">
                        {ord.items.map((it) => (
                          <div
                            key={it.id}
                            className="flex items-center gap-1.5 shrink-0 bg-gray-50 p-1.5 rounded-lg border border-gray-100"
                          >
                            {it.imageUrl ? (
                              <img
                                src={it.imageUrl}
                                alt={it.title}
                                className="w-8 h-8 rounded object-cover"
                              />
                            ) : (
                              <div className="w-8 h-8 rounded bg-gray-200 flex items-center justify-center text-gray-400">
                                <Package size={14} />
                              </div>
                            )}
                            <div className="text-[10px] max-w-[130px] truncate">
                              <p className="font-semibold text-gray-800 truncate">{it.title}</p>
                              <p className="text-gray-500">Qty: {it.quantity}</p>
                            </div>
                          </div>
                        ))}
                      </div>

                      <div className="flex items-center justify-between pt-1 border-t border-gray-100">
                        <p className="text-[10px] text-gray-500 truncate max-w-[170px]">
                          Delivering to: {ord.city} ({ord.pincode})
                        </p>
                        <button
                          onClick={() => setTrackedOrder(ord)}
                          className="px-3 py-1.5 bg-[#1e3a8a] text-white text-xs font-bold rounded-lg shadow-xs hover:bg-blue-800 transition tap-effect flex items-center gap-1"
                        >
                          <span>Track & Manage</span>
                          <ChevronRight size={13} />
                        </button>
                      </div>
                    </div>
                  ))}
                </div>
              )}
            </div>
          ) : activeTab === 'account' ? (
            /* 5. ACCOUNT / PROFILE & ADDRESSES TAB */
            <div className="p-3 space-y-3">
              {/* Profile Card */}
              <div className="bg-[#1e3a8a] text-white p-4 rounded-2xl shadow-md">
                <div className="flex items-center gap-3">
                  <div className="w-12 h-12 rounded-full bg-white text-[#1e3a8a] flex items-center justify-center font-black text-xl shadow">
                    {currentUser?.fullName?.[0]?.toUpperCase() || 'S'}
                  </div>
                  <div className="flex-1 min-w-0">
                    <h3 className="font-black text-base leading-tight truncate">
                      {currentUser?.fullName || 'Guest User'}
                    </h3>
                    <p className="text-xs text-blue-200 truncate">
                      {currentUser?.email || 'Not signed in'}
                    </p>
                    <p className="text-xs text-blue-200 font-mono">
                      {currentUser?.phone ? `+91 ${currentUser.phone}` : 'Phone not set'}
                    </p>
                  </div>
                  {currentUser && (
                    <button
                      onClick={() => setShowProfileForm((v) => !v)}
                      className="px-2.5 py-1 bg-blue-800 hover:bg-blue-700 text-xs font-bold rounded-lg border border-blue-600 flex items-center gap-1"
                    >
                      <Edit3 size={12} /> {showProfileForm ? 'Close' : 'Edit'}
                    </button>
                  )}
                </div>

                <div className="mt-3 pt-3 border-t border-blue-800/80 flex items-center justify-between">
                  <span className="text-[11px] text-blue-200">Active View Mode:</span>
                  <span className="text-xs font-bold px-2 py-0.5 rounded bg-[#f97316] text-white capitalize">
                    {activeRole} View
                  </span>
                </div>
              </div>

              {profileFeedback && (
                <div className="p-2.5 bg-blue-50 border border-blue-200 text-blue-900 rounded-xl text-xs font-bold">
                  {profileFeedback}
                </div>
              )}

              {/* Profile Edit Form */}
              {currentUser && showProfileForm && (
                <form
                  onSubmit={handleSaveProfileSubmit}
                  className="bg-white border border-gray-200 rounded-xl p-3.5 space-y-2.5 shadow-xs text-xs"
                >
                  <h4 className="font-bold text-gray-900 flex items-center gap-1.5">
                    <UserCheck size={14} className="text-[#1e3a8a]" /> Edit Customer Profile
                  </h4>
                  <div className="grid grid-cols-2 gap-2">
                    <input
                      type="text"
                      required
                      placeholder="Full Name"
                      value={profName}
                      onChange={(e) => setProfName(e.target.value)}
                      className="px-2.5 py-1.5 border border-gray-300 rounded-lg"
                    />
                    <input
                      type="tel"
                      maxLength={10}
                      placeholder="10-digit Mobile"
                      value={profPhone}
                      onChange={(e) => setProfPhone(e.target.value.replace(/\D/g, ''))}
                      className="px-2.5 py-1.5 border border-gray-300 rounded-lg font-mono"
                    />
                  </div>
                  <div className="grid grid-cols-3 gap-2">
                    <input
                      type="text"
                      placeholder="City"
                      value={profCity}
                      onChange={(e) => setProfCity(e.target.value)}
                      className="px-2 py-1.5 border border-gray-300 rounded-lg"
                    />
                    <select
                      value={profState}
                      onChange={(e) => setProfState(e.target.value)}
                      className="px-2 py-1.5 border border-gray-300 rounded-lg bg-white"
                    >
                      {INDIAN_STATES.map((st) => (
                        <option key={st} value={st}>
                          {st}
                        </option>
                      ))}
                    </select>
                    <input
                      type="text"
                      maxLength={6}
                      placeholder="PIN Code"
                      value={profPincode}
                      onChange={(e) => setProfPincode(e.target.value.replace(/\D/g, ''))}
                      className="px-2 py-1.5 border border-gray-300 rounded-lg font-mono"
                    />
                  </div>
                  <input
                    type="text"
                    placeholder="Default Street / House Address"
                    value={profAddress}
                    onChange={(e) => setProfAddress(e.target.value)}
                    className="w-full px-2.5 py-1.5 border border-gray-300 rounded-lg"
                  />
                  <button
                    type="submit"
                    disabled={savingProfile || !marketplaceWritesEnabled}
                    className="w-full py-2 bg-[#1e3a8a] text-white font-bold rounded-lg disabled:opacity-50"
                  >
                    {savingProfile ? 'Saving...' : 'Save Profile'}
                  </button>
                </form>
              )}

              {/* Saved Delivery Addresses Book */}
              {currentUser && (
                <div className="bg-white rounded-xl border border-gray-200 p-3.5 space-y-2.5 shadow-xs">
                  <div className="flex items-center justify-between">
                    <h4 className="text-xs font-bold text-gray-900 flex items-center gap-1.5">
                      <MapPin size={14} className="text-[#f97316]" /> Saved Delivery Addresses ({addresses.length})
                    </h4>
                    <button
                      disabled={!marketplaceWritesEnabled}
                      onClick={() => openAddressEditor()}
                      className="text-[11px] font-bold text-[#1e3a8a] flex items-center gap-1 hover:underline disabled:opacity-40"
                    >
                      <Plus size={12} /> Add Address
                    </button>
                  </div>

                  {showAddrForm && (
                    <form
                      onSubmit={handleSaveAddressSubmit}
                      className="p-2.5 bg-gray-50 rounded-xl border border-gray-200 space-y-2 text-xs"
                    >
                      {addrFeedback && <p className="text-red-600 font-bold">{addrFeedback}</p>}
                      <div className="grid grid-cols-3 gap-2">
                        <input
                          type="text"
                          required
                          placeholder="Label (Home/Work)"
                          value={addrLabel}
                          onChange={(e) => setAddrLabel(e.target.value)}
                          className="px-2 py-1.5 border border-gray-300 rounded bg-white"
                        />
                        <input
                          type="text"
                          required
                          placeholder="Recipient Name"
                          value={addrName}
                          onChange={(e) => setAddrName(e.target.value)}
                          className="col-span-2 px-2 py-1.5 border border-gray-300 rounded bg-white"
                        />
                      </div>
                      <input
                        type="tel"
                        required
                        maxLength={10}
                        pattern="[0-9]{10}"
                        placeholder="10-digit Mobile *"
                        value={addrPhone}
                        onChange={(e) => setAddrPhone(e.target.value.replace(/\D/g, ''))}
                        className="w-full px-2 py-1.5 border border-gray-300 rounded font-mono bg-white"
                      />
                      <textarea
                        rows={2}
                        required
                        placeholder="House No., Street, Landmark *"
                        value={addrLine}
                        onChange={(e) => setAddrLine(e.target.value)}
                        className="w-full px-2 py-1.5 border border-gray-300 rounded bg-white"
                      />
                      <div className="grid grid-cols-3 gap-2">
                        <input
                          type="text"
                          required
                          placeholder="City *"
                          value={addrCity}
                          onChange={(e) => setAddrCity(e.target.value)}
                          className="px-2 py-1.5 border border-gray-300 rounded bg-white"
                        />
                        <select
                          required
                          value={addrState}
                          onChange={(e) => setAddrState(e.target.value)}
                          className="px-2 py-1.5 border border-gray-300 rounded bg-white"
                        >
                          {INDIAN_STATES.map((st) => (
                            <option key={st} value={st}>
                              {st}
                            </option>
                          ))}
                        </select>
                        <input
                          type="text"
                          required
                          maxLength={6}
                          pattern="[1-9][0-9]{5}"
                          placeholder="Pincode *"
                          value={addrPincode}
                          onChange={(e) => setAddrPincode(e.target.value.replace(/\D/g, ''))}
                          className="px-2 py-1.5 border border-gray-300 rounded font-mono bg-white"
                        />
                      </div>
                      <label className="flex items-center gap-1.5 text-[11px] font-medium">
                        <input
                          type="checkbox"
                          checked={addrDefault}
                          onChange={(e) => setAddrDefault(e.target.checked)}
                        />
                        <span>Set as default delivery address</span>
                      </label>
                      <div className="flex gap-2">
                        <button
                          type="submit"
                          disabled={savingAddr || !marketplaceWritesEnabled}
                          className="flex-1 py-1.5 bg-[#1e3a8a] text-white font-bold rounded-lg disabled:opacity-50"
                        >
                          {savingAddr ? 'Saving...' : 'Save Address'}
                        </button>
                        <button
                          type="button"
                          onClick={() => setShowAddrForm(false)}
                          className="px-3 py-1.5 bg-gray-200 text-gray-700 font-bold rounded-lg"
                        >
                          Cancel
                        </button>
                      </div>
                    </form>
                  )}

                  {addresses.length === 0 ? (
                    <p className="text-[11px] text-gray-500">
                      No saved addresses yet. Add one for faster Cash on Delivery checkout.
                    </p>
                  ) : (
                    <div className="space-y-2">
                      {addresses.map((addr) => (
                        <div
                          key={addr.id}
                          className="p-2.5 bg-gray-50 rounded-lg border border-gray-200 flex items-start justify-between gap-2 text-xs"
                        >
                          <div>
                            <div className="flex items-center gap-1.5">
                              <span className="font-bold text-gray-900">{addr.label}</span>
                              {addr.isDefault && (
                                <span className="text-[9px] font-bold bg-blue-100 text-[#1e3a8a] px-1.5 py-0.2 rounded">
                                  Default
                                </span>
                              )}
                            </div>
                            <p className="text-[11px] text-gray-700">
                              {addr.fullName} • +91 {addr.phone}
                            </p>
                            <p className="text-[10px] text-gray-500">
                              {addr.addressLine}, {addr.city}, {addr.state} - {addr.pincode}
                            </p>
                          </div>
                          <div className="flex gap-1 shrink-0">
                            <button
                              disabled={!marketplaceWritesEnabled}
                              onClick={() => openAddressEditor(addr)}
                              className="p-1 text-gray-500 hover:text-[#1e3a8a] disabled:opacity-40"
                              title="Edit Address"
                            >
                              <Edit3 size={13} />
                            </button>
                            <button
                              disabled={!marketplaceWritesEnabled}
                              onClick={async () => {
                                setAddrFeedback('');
                                try {
                                  await deleteCustomerAddress(addr.id);
                                } catch (err: any) {
                                  setAddrFeedback(err?.message || 'Unable to delete address.');
                                }
                              }}
                              className="p-1 text-gray-400 hover:text-red-600 disabled:opacity-40"
                              title="Delete Address"
                            >
                              <Trash2 size={13} />
                            </button>
                          </div>
                        </div>
                      ))}
                    </div>
                  )}
                </div>
              )}

              {/* Database Settings Card */}
              <DatabaseSettingsCard />

              {/* Action Menu List */}
              <div className="bg-white rounded-xl border border-gray-200 divide-y divide-gray-100 shadow-xs text-xs">
                <button
                  onClick={() => setIsWishlistOpen(true)}
                  className="w-full p-3.5 flex items-center justify-between hover:bg-gray-50 transition"
                >
                  <div className="flex items-center gap-2.5">
                    <div className="p-2 bg-red-50 text-red-500 rounded-lg">
                      <Heart size={16} />
                    </div>
                    <div className="text-left">
                      <p className="font-bold text-gray-900">Saved Wishlist ({wishlistIds.length})</p>
                      <p className="text-[11px] text-gray-500">View your bookmarked products</p>
                    </div>
                  </div>
                  <ChevronRight size={16} className="text-gray-400" />
                </button>

                <button
                  onClick={() => {
                    setActiveRole('seller');
                    setActiveTab('sell');
                  }}
                  className="w-full p-3.5 flex items-center justify-between hover:bg-gray-50 transition"
                >
                  <div className="flex items-center gap-2.5">
                    <div className="p-2 bg-orange-100 text-[#ea580c] rounded-lg">
                      <Store size={16} />
                    </div>
                    <div className="text-left">
                      <p className="font-bold text-gray-900">SARVEX Seller Hub</p>
                      <p className="text-[11px] text-gray-500">Register store, upload KYC & manage products</p>
                    </div>
                  </div>
                  <ChevronRight size={16} className="text-gray-400" />
                </button>

                {currentUser?.role === 'admin' && (
                  <button
                    onClick={() => {
                      setActiveRole('admin');
                      setActiveTab('admin');
                    }}
                    className="w-full p-3.5 flex items-center justify-between hover:bg-gray-50 transition"
                  >
                    <div className="flex items-center gap-2.5">
                      <div className="p-2 bg-blue-100 text-[#1e3a8a] rounded-lg">
                        <ShieldCheck size={16} />
                      </div>
                      <div className="text-left">
                        <p className="font-bold text-gray-900">Central Admin Console</p>
                        <p className="text-[11px] text-gray-500">Approve sellers, payouts, banners & audit logs</p>
                      </div>
                    </div>
                    <ChevronRight size={16} className="text-gray-400" />
                  </button>
                )}

                <button
                  onClick={() => setIsAuthModalOpen(true)}
                  className="w-full p-3.5 flex items-center justify-between hover:bg-gray-50 transition"
                >
                  <div className="flex items-center gap-2.5">
                    <div className="p-2 bg-gray-100 text-gray-700 rounded-lg">
                      <PhoneCall size={16} />
                    </div>
                    <div className="text-left">
                      <p className="font-bold text-gray-900">Account Sign-In / Session</p>
                      <p className="text-[11px] text-gray-500">Sign in, create account, or sign out</p>
                    </div>
                  </div>
                  <ChevronRight size={16} className="text-gray-400" />
                </button>
              </div>

              {/* Android Install Instructions */}
              <div className="bg-gradient-to-r from-blue-50 to-orange-50 border border-blue-200/80 rounded-xl p-3.5 space-y-2">
                <h4 className="font-bold text-xs text-[#1e3a8a] flex items-center gap-1.5">
                  <Download size={14} className="text-[#f97316]" /> Android App Access:
                </h4>
                <p className="text-[11px] text-gray-700 leading-normal">
                  In Chrome on Android, tap the menu <strong>⋮</strong> and select <strong>"Add to Home screen"</strong> for a full-screen shortcut, or install the release APK generated via the project Android build workflow.
                </p>
              </div>
            </div>
          ) : (
            /* 6. HOME BUYER MARKETPLACE (Default) */
            <div className="space-y-3">
              {/* Banner Carousel */}
              <BannerSlider
                onRegisterSellerClick={() => {
                  setActiveRole('seller');
                  setActiveTab('sell');
                }}
                onExploreDealsClick={(catSlug) => {
                  setSelectedCategory(catSlug || null);
                  setSearchQuery('');
                  if (!catSlug) setSortBy('discount_desc');
                }}
              />

              {/* 3 Marketplace Standards Bar */}
              <div className="mx-3 grid grid-cols-3 gap-1.5 py-2 px-1 bg-white rounded-xl border border-gray-200 shadow-xs text-center">
                <div className="flex flex-col items-center justify-center p-1">
                  <Truck size={16} className="text-[#f97316] mb-0.5" />
                  <span className="text-[10px] font-bold text-gray-900 leading-tight">Cash on Delivery</span>
                  <span className="text-[9px] text-gray-500">Pay at Doorstep</span>
                </div>
                <div className="flex flex-col items-center justify-center p-1 border-x border-gray-100">
                  <RotateCcw size={16} className="text-[#1e3a8a] mb-0.5" />
                  <span className="text-[10px] font-bold text-gray-900 leading-tight">Easy Cancellation</span>
                  <span className="text-[9px] text-gray-500">Before packing</span>
                </div>
                <div className="flex flex-col items-center justify-center p-1">
                  <ShieldCheck size={16} className="text-emerald-600 mb-0.5" />
                  <span className="text-[10px] font-bold text-gray-900 leading-tight">Admin-Reviewed</span>
                  <span className="text-[9px] text-gray-500">Verified stores</span>
                </div>
              </div>

              {/* Categories Bar */}
              <CategoryChips onSelectCategory={() => {}} />

              {/* Search or Filter status notice */}
              {(searchQuery || selectedCategory || inStockOnly) && (
                <div className="mx-3 px-3 py-2 bg-blue-50 border border-blue-200 rounded-xl flex items-center justify-between text-xs">
                  <span className="text-gray-700 truncate">
                    Filter:{' '}
                    <strong>{searchQuery ? `"${searchQuery}"` : ''}</strong>
                    {selectedCategory ? ` [${selectedCategory}]` : ''}
                    {inStockOnly ? ' [In Stock]' : ''}
                  </span>
                  <button
                    onClick={() => {
                      setSearchQuery('');
                      setSelectedCategory(null);
                      setInStockOnly(false);
                    }}
                    className="text-[#1e3a8a] font-bold underline shrink-0 ml-2"
                  >
                    Clear All
                  </button>
                </div>
              )}

              {/* Products Feed + Sort & Availability Bar */}
              <div className="px-3">
                <div className="flex items-center justify-between gap-2 mb-2">
                  <h3 className="text-xs font-black text-gray-900 uppercase tracking-wider flex items-center gap-1.5">
                    <span className="w-1.5 h-3.5 bg-[#1e3a8a] rounded-full"></span>
                    Products ({displayProducts.length})
                  </h3>

                  <div className="flex items-center gap-1.5">
                    <button
                      onClick={() => setInStockOnly((v) => !v)}
                      className={`text-[10px] font-bold px-2 py-1 rounded-lg border transition ${
                        inStockOnly
                          ? 'bg-emerald-600 text-white border-emerald-600'
                          : 'bg-white text-gray-600 border-gray-300'
                      }`}
                    >
                      In Stock
                    </button>

                    <div className="relative flex items-center">
                      <ArrowUpDown size={11} className="absolute left-2 text-gray-500 pointer-events-none" />
                      <select
                        aria-label="Sort products"
                        value={sortBy}
                        onChange={(e) => setSortBy(e.target.value as SortOption)}
                        className="text-[10px] font-bold pl-6 pr-2 py-1 border border-gray-300 rounded-lg bg-white text-gray-800 focus:outline-none focus:ring-1 focus:ring-[#1e3a8a]"
                      >
                        <option value="featured">Featured</option>
                        <option value="price_asc">Price: Low-High</option>
                        <option value="price_desc">Price: High-Low</option>
                        <option value="rating_desc">Top Rated</option>
                        <option value="discount_desc">Best Discount</option>
                      </select>
                    </div>
                  </div>
                </div>

                {isLoading && displayProducts.length === 0 ? (
                  <div className="text-center py-12 px-4 bg-white rounded-xl border border-gray-200 flex flex-col items-center gap-2">
                    <Loader2 size={24} className="animate-spin text-[#1e3a8a]" />
                    <p className="text-xs font-bold text-gray-700">Loading live catalog from Supabase...</p>
                  </div>
                ) : displayProducts.length === 0 ? (
                  <div className="text-center py-12 px-4 bg-white rounded-xl border border-gray-200">
                    <p className="font-bold text-gray-800 text-sm mb-1">No matching products found</p>
                    <p className="text-xs text-gray-500 mb-3">
                      {searchQuery || selectedCategory || inStockOnly
                        ? 'Try clearing your search or category filter.'
                        : 'Approved seller listings appear here once published in Supabase.'}
                    </p>
                    {(searchQuery || selectedCategory || inStockOnly) && (
                      <button
                        onClick={() => {
                          setSearchQuery('');
                          setSelectedCategory(null);
                          setInStockOnly(false);
                        }}
                        className="px-4 py-2 bg-[#1e3a8a] text-white text-xs font-bold rounded-lg shadow"
                      >
                        Show All Products
                      </button>
                    )}
                  </div>
                ) : (
                  <div className="grid grid-cols-2 gap-2.5">
                    {displayProducts.map((product) => (
                      <ProductCard
                        key={product.id}
                        product={product}
                        onSelect={(prod) => setSelectedProduct(prod)}
                      />
                    ))}
                  </div>
                )}
              </div>
            </div>
          )}
        </main>

        {/* Android Bottom Navigation */}
        <BottomNav
          activeTab={activeTab}
          onTabChange={(tab) => {
            setActiveTab(tab);
            if (tab === 'home') {
              setActiveRole('customer');
            } else if (tab === 'sell') {
              setActiveRole('seller');
            } else if (tab === 'admin') {
              setActiveRole('admin');
            }
          }}
          onOpenCart={() => setIsCartOpen(true)}
        />

        {/* Global Modals & Drawers */}
        <ProductDetailModal
          product={selectedProduct}
          onClose={() => setSelectedProduct(null)}
          onBuyNow={handleBuyNow}
        />

        <CartDrawer
          isOpen={isCartOpen}
          onClose={() => setIsCartOpen(false)}
          onProceedToCheckout={() => setIsCheckoutOpen(true)}
        />

        <CheckoutModal
          isOpen={isCheckoutOpen}
          onClose={() => setIsCheckoutOpen(false)}
          onOrderSuccess={handleOrderSuccess}
          onOpenAuth={() => {
            setIsCheckoutOpen(false);
            setIsAuthModalOpen(true);
          }}
        />

        <OrderTrackingModal
          order={trackedOrder}
          onClose={() => setTrackedOrder(null)}
        />

        <WishlistModal
          isOpen={isWishlistOpen}
          onClose={() => setIsWishlistOpen(false)}
          onSelectProduct={(prod) => setSelectedProduct(prod)}
        />

        <SupabaseConnectModal
          isOpen={isSupabaseModalOpen}
          onClose={() => setIsSupabaseModalOpen(false)}
        />

        <AuthModal
          isOpen={isAuthModalOpen}
          onClose={() => setIsAuthModalOpen(false)}
        />
      </div>
    </div>
  );
}
