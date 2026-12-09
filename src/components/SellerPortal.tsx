import React, { useEffect, useState } from 'react';
import {
  Store,
  Plus,
  Package,
  CheckCircle,
  Clock,
  Archive,
  RotateCcw,
  Edit3,
  Upload,
  FileText,
  Eye,
  X,
  Truck,
  Wallet,
  Ban,
  AlertCircle,
  Loader2,
  Lock
} from 'lucide-react';
import { useMarketplace } from '../lib/marketplaceStore';
import { Product } from '../types/marketplace';

const INDIAN_STATES = [
  'Andhra Pradesh', 'Arunachal Pradesh', 'Assam', 'Bihar', 'Chhattisgarh',
  'Delhi', 'Goa', 'Gujarat', 'Haryana', 'Himachal Pradesh', 'Jammu and Kashmir',
  'Jharkhand', 'Karnataka', 'Kerala', 'Madhya Pradesh', 'Maharashtra', 'Manipur',
  'Meghalaya', 'Mizoram', 'Nagaland', 'Odisha', 'Punjab', 'Rajasthan', 'Sikkim',
  'Tamil Nadu', 'Telangana', 'Tripura', 'Uttar Pradesh', 'Uttarakhand', 'West Bengal'
];

export const SellerPortal: React.FC = () => {
  const {
    sellers,
    products,
    sellerOrders: syncedSellerOrders,
    categories,
    sellerPayouts,
    currentUser,
    marketplaceWritesEnabled,
    registerSeller,
    addProduct,
    updateProduct,
    archiveProduct,
    archiveSellerShop,
    updateOrderItemsStatus,
    cancelOrderItem,
    uploadProductImage,
    uploadKycDocument,
    getKycDocumentSignedUrl,
  } = useMarketplace();

  // A seller only manages the shop owned by the authenticated Supabase user.
  const activeSeller = sellers.find((seller) => seller.userId === currentUser?.id) || null;

  type SellerTab = 'catalog' | 'product_form' | 'orders' | 'payouts_kyc' | 'register';
  const [activeTab, setActiveTab] = useState<SellerTab>(activeSeller ? 'catalog' : 'register');

  useEffect(() => {
    if (activeSeller && activeTab === 'register') {
      setActiveTab('catalog');
    } else if (!activeSeller && activeTab !== 'register') {
      setActiveTab('register');
    } else if (activeSeller?.isArchived && activeTab === 'product_form') {
      setActiveTab('catalog');
    }
  }, [activeSeller, activeTab]);

  // Registration Form State
  const [storeName, setStoreName] = useState('');
  const [ownerName, setOwnerName] = useState(currentUser?.fullName || '');
  const [sellerPhone, setSellerPhone] = useState(currentUser?.phone || '');
  const [sellerEmail, setSellerEmail] = useState(currentUser?.email || '');
  const [sellerCity, setSellerCity] = useState(currentUser?.city || '');
  const [sellerState, setSellerState] = useState(currentUser?.state || 'Maharashtra');
  const [sellerPincode, setSellerPincode] = useState(currentUser?.pincode || '');
  const [pickupAddress, setPickupAddress] = useState('');
  const [upiId, setUpiId] = useState('');
  const [bankAccount, setBankAccount] = useState('');
  const [ifscCode, setIfscCode] = useState('');
  const [regKycFile, setRegKycFile] = useState<File | null>(null);
  const [isSubmittingReg, setIsSubmittingReg] = useState(false);

  // Add / Edit Product Form State
  const [editingProductId, setEditingProductId] = useState<string | null>(null);
  const [newTitle, setNewTitle] = useState('');
  const [newDesc, setNewDesc] = useState('');
  const [newCategory, setNewCategory] = useState(categories[0]?.slug || 'electronics');
  const [newPrice, setNewPrice] = useState<number | ''>('');
  const [newMrp, setNewMrp] = useState<number | ''>('');
  const [newStock, setNewStock] = useState<number | ''>(20);
  const [newImageUrl, setNewImageUrl] = useState('');
  const [isUploadingImg, setIsUploadingImg] = useState(false);
  const [isSavingProduct, setIsSavingProduct] = useState(false);

  // KYC Upload & Preview State
  const [isUploadingKyc, setIsUploadingKyc] = useState(false);
  const [kycPreviewUrl, setKycPreviewUrl] = useState<string | null>(null);
  const [loadingKycPreview, setLoadingKycPreview] = useState(false);

  // Catalog filter & notifications
  const [catalogFilter, setCatalogFilter] = useState<'active' | 'archived' | 'all'>('active');
  const [productSuccessMsg, setProductSuccessMsg] = useState('');
  const [actionError, setActionError] = useState('');
  const [busyOrderId, setBusyOrderId] = useState<string | null>(null);

  // Computed Seller Metrics (strictly from real synced DB records)
  const sellerProducts = products.filter((p) => p.sellerId === activeSeller?.id);
  const visibleSellerProducts = sellerProducts.filter((p) => {
    if (catalogFilter === 'active') return !p.isArchived;
    if (catalogFilter === 'archived') return Boolean(p.isArchived);
    return true;
  });
  const sellerOrders = syncedSellerOrders.filter((o) =>
    o.items.some((item) => item.sellerId === activeSeller?.id)
  );
  const myPayouts = sellerPayouts.filter((p) => p.sellerShopId === activeSeller?.id);

  const computeSellerItemFinancials = (deliveredOnly: boolean) => {
    let gross = 0;
    let commission = 0;
    let net = 0;
    for (const order of sellerOrders) {
      for (const item of order.items) {
        if (item.sellerId !== activeSeller?.id) continue;
        const st = item.itemStatus || order.status || 'placed';
        if (st === 'cancelled') continue;
        if (deliveredOnly && st !== 'delivered') continue;
        const itemGross = item.price * item.quantity;
        const rate = item.commissionRate ?? activeSeller?.commissionRate ?? 10;
        const itemComm =
          item.commissionAmount !== undefined
            ? item.commissionAmount
            : Number(((itemGross * rate) / 100).toFixed(2));
        const itemNet =
          item.sellerPayableAmount !== undefined
            ? item.sellerPayableAmount
            : Number((itemGross - itemComm).toFixed(2));
        gross += itemGross;
        commission += itemComm;
        net += itemNet;
      }
    }
    return {
      gross: Number(gross.toFixed(2)),
      commission: Number(commission.toFixed(2)),
      net: Number(net.toFixed(2)),
    };
  };

  const activeFinancials = computeSellerItemFinancials(false);
  const deliveredFinancials = computeSellerItemFinancials(true);
  const totalSettledPayouts = myPayouts
    .filter((p) => p.payoutStatus === 'settled')
    .reduce((sum, p) => sum + p.netPayable, 0);

  const resetProductForm = () => {
    setEditingProductId(null);
    setNewTitle('');
    setNewDesc('');
    setNewCategory(categories[0]?.slug || 'electronics');
    setNewPrice('');
    setNewMrp('');
    setNewStock(20);
    setNewImageUrl('');
  };

  const startEditProduct = (prod: Product) => {
    setActionError('');
    setEditingProductId(prod.id);
    setNewTitle(prod.title);
    setNewDesc(prod.description);
    setNewCategory(prod.category);
    setNewPrice(prod.price);
    setNewMrp(prod.mrp);
    setNewStock(prod.stock);
    setNewImageUrl(prod.imageUrl);
    setActiveTab('product_form');
  };

  const handleProductImageUpload = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    if (!file) return;
    setActionError('');
    setIsUploadingImg(true);
    try {
      const publicUrl = await uploadProductImage(file);
      setNewImageUrl(publicUrl);
      setProductSuccessMsg('Product image uploaded to Supabase Storage.');
      setTimeout(() => setProductSuccessMsg(''), 3000);
    } catch (err: any) {
      setActionError(err?.message || 'Unable to upload product image.');
    } finally {
      setIsUploadingImg(false);
      e.target.value = '';
    }
  };

  const handleExistingKycUpload = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    if (!file || !activeSeller) return;
    setActionError('');
    setIsUploadingKyc(true);
    try {
      await uploadKycDocument(file, activeSeller.id);
      setProductSuccessMsg('KYC document uploaded securely for admin review.');
      setTimeout(() => setProductSuccessMsg(''), 3500);
    } catch (err: any) {
      setActionError(err?.message || 'Unable to upload KYC document.');
    } finally {
      setIsUploadingKyc(false);
      e.target.value = '';
    }
  };

  const handlePreviewKyc = async () => {
    if (!activeSeller?.kycDocumentPath) return;
    setActionError('');
    setLoadingKycPreview(true);
    try {
      const url = await getKycDocumentSignedUrl(activeSeller.kycDocumentPath);
      setKycPreviewUrl(url);
    } catch (err: any) {
      setActionError(err?.message || 'Unable to fetch temporary KYC document link.');
    } finally {
      setLoadingKycPreview(false);
    }
  };

  const handleRegisterSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setActionError('');
    if (!currentUser) {
      setActionError('Please sign in to submit a seller store application.');
      return;
    }
    if (
      !storeName.trim() ||
      !ownerName.trim() ||
      !sellerPhone.trim() ||
      !sellerEmail.trim() ||
      !sellerCity.trim() ||
      !sellerState.trim() ||
      !/^[1-9][0-9]{5}$/.test(sellerPincode.trim()) ||
      !pickupAddress.trim()
    ) {
      setActionError('Please complete all required store fields including a valid 6-digit PIN code.');
      return;
    }

    setIsSubmittingReg(true);
    try {
      let uploadedKycPath: string | undefined;
      if (regKycFile) {
        uploadedKycPath = await uploadKycDocument(regKycFile);
      }

      await registerSeller({
        userId: currentUser.id,
        storeName: storeName.trim(),
        ownerName: ownerName.trim(),
        phone: sellerPhone.trim(),
        email: sellerEmail.trim(),
        city: sellerCity.trim(),
        state: sellerState.trim(),
        pincode: sellerPincode.trim(),
        pickupAddress: pickupAddress.trim(),
        upiId: upiId.trim() || undefined,
        bankAccount: bankAccount.trim() || undefined,
        ifscCode: ifscCode.trim().toUpperCase() || undefined,
        kycDocumentPath: uploadedKycPath,
      });
      setProductSuccessMsg('Seller application submitted. Admin review is required before listing products.');
      setActiveTab('catalog');
    } catch (error: any) {
      setActionError(error?.message || 'Seller application could not be saved.');
    } finally {
      setIsSubmittingReg(false);
    }
  };

  const handleSaveProductSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setActionError('');
    if (!activeSeller || activeSeller.status !== 'approved') {
      setActionError('Your store must be approved by an admin before listing or editing products.');
      return;
    }
    if (!newTitle.trim() || !newPrice || !newMrp || !newImageUrl.trim()) {
      setActionError('Product title, selling price, MRP, and image URL are required.');
      return;
    }
    if (Number(newMrp) < Number(newPrice)) {
      setActionError('MRP must be greater than or equal to the selling price.');
      return;
    }

    setIsSavingProduct(true);
    try {
      if (editingProductId) {
        await updateProduct(editingProductId, {
          title: newTitle.trim(),
          description: newDesc.trim(),
          category: newCategory,
          price: Number(newPrice),
          mrp: Number(newMrp),
          stock: Number(newStock) || 0,
          imageUrl: newImageUrl.trim(),
        });
        setProductSuccessMsg(`"${newTitle.trim()}" updated in marketplace.`);
      } else {
        await addProduct({
          sellerId: activeSeller.id,
          sellerName: activeSeller.storeName,
          title: newTitle.trim(),
          description: newDesc.trim(),
          category: newCategory,
          price: Number(newPrice),
          mrp: Number(newMrp),
          stock: Number(newStock) || 0,
          imageUrl: newImageUrl.trim(),
          isCodAvailable: true,
          isFeatured: false,
        });
        setProductSuccessMsg(`"${newTitle.trim()}" published to catalog.`);
      }
      setTimeout(() => setProductSuccessMsg(''), 3500);
      resetProductForm();
      setActiveTab('catalog');
    } catch (error: any) {
      setActionError(error?.message || 'Product could not be saved.');
    } finally {
      setIsSavingProduct(false);
    }
  };

  const handleItemStep = async (
    itemIds: string[],
    nextStatus: 'confirmed' | 'packed' | 'shipped',
    busyKey: string
  ) => {
    setActionError('');
    setBusyOrderId(busyKey);
    try {
      await updateOrderItemsStatus(itemIds, nextStatus);
      setProductSuccessMsg(`Item status updated to ${nextStatus.replace(/_/g, ' ')}.`);
      setTimeout(() => setProductSuccessMsg(''), 3000);
    } catch (err: any) {
      setActionError(err?.message || 'Unable to update order item fulfillment status.');
    } finally {
      setBusyOrderId(null);
    }
  };

  const handleSellerCancelItem = async (itemId: string) => {
    setActionError('');
    setBusyOrderId(itemId);
    try {
      await cancelOrderItem(itemId);
      setProductSuccessMsg('Order item cancelled and stock restored.');
      setTimeout(() => setProductSuccessMsg(''), 3000);
    } catch (err: any) {
      setActionError(err?.message || 'Unable to cancel this order item.');
    } finally {
      setBusyOrderId(null);
    }
  };

  return (
    <div className="pb-20 max-w-screen-md mx-auto">
      {/* Top Banner */}
      <div className="bg-[#1e3a8a] text-white p-4">
        <div className="flex items-center justify-between mb-3">
          <div className="flex items-center gap-2">
            <div className="p-2 bg-[#f97316] rounded-xl text-white">
              <Store size={22} />
            </div>
            <div>
              <h1 className="text-base sm:text-lg font-black tracking-tight">
                SARVEX Seller Hub
              </h1>
              <p className="text-xs text-blue-200">
                Catalog, Fulfillment, KYC & Settlements
              </p>
            </div>
          </div>
          {activeSeller && (
            <span className="text-[11px] font-bold bg-blue-900/80 border border-blue-700 px-2.5 py-1 rounded-lg">
              Fee: {activeSeller.commissionRate}%
            </span>
          )}
        </div>

        {/* Vendor Status Banner */}
        {activeSeller && (
          <div className="flex items-center justify-between bg-blue-900/60 rounded-xl px-3 py-2 text-xs border border-blue-700/50">
            <div className="flex items-center gap-2">
              <span className="text-gray-300">Store Status:</span>
              {activeSeller.status === 'approved' ? (
                <span className="flex items-center gap-1 text-emerald-300 font-bold bg-emerald-950/80 px-2 py-0.5 rounded-full border border-emerald-500/40">
                  <CheckCircle size={12} /> Approved & Active
                </span>
              ) : activeSeller.status === 'pending' ? (
                <span className="flex items-center gap-1 text-amber-300 font-bold bg-amber-950/80 px-2 py-0.5 rounded-full border border-amber-500/40">
                  <Clock size={12} /> Pending Admin Approval
                </span>
              ) : activeSeller.status === 'suspended' ? (
                <span className="flex items-center gap-1 text-red-200 font-bold bg-red-950/80 px-2 py-0.5 rounded-full border border-red-500/40">
                  <Ban size={12} /> Suspended
                </span>
              ) : (
                <span className="text-red-300 font-bold">Rejected</span>
              )}
            </div>

            <div className="flex items-center gap-2 flex-wrap">
              {activeSeller.isArchived && (
                <span className="text-[10px] font-bold bg-gray-800 text-gray-200 px-2 py-0.5 rounded-full">
                  Archived Store
                </span>
              )}
              {activeSeller.status === 'pending' && (
                <span className="text-[11px] text-amber-200 font-medium">
                  Under Admin Review
                </span>
              )}
              {!activeSeller.isArchived && marketplaceWritesEnabled && (
                <button
                  type="button"
                  onClick={async () => {
                    setActionError('');
                    try {
                      await archiveSellerShop(activeSeller.id, true);
                      setProductSuccessMsg('Store archived from public buyer catalog.');
                    } catch (err: any) {
                      setActionError(err?.message || 'Unable to archive store.');
                    }
                  }}
                  className="text-[10px] font-bold bg-blue-800 hover:bg-blue-700 text-blue-100 px-2 py-0.5 rounded border border-blue-600"
                >
                  Archive Store
                </button>
              )}
            </div>
          </div>
        )}
      </div>

      {/* Tabs */}
      <div className="flex border-b border-gray-200 bg-white sticky top-[95px] z-20 overflow-x-auto no-scrollbar">
        {activeSeller && (
          <button
            onClick={() => setActiveTab('catalog')}
            className={`flex-1 min-w-[90px] py-2.5 text-xs font-bold text-center border-b-2 transition ${
              activeTab === 'catalog'
                ? 'border-[#1e3a8a] text-[#1e3a8a] bg-blue-50/40'
                : 'border-transparent text-gray-500 hover:text-gray-900'
            }`}
          >
            Catalog ({sellerProducts.length})
          </button>
        )}
        {activeSeller && activeSeller.status === 'approved' && !activeSeller.isArchived && (
          <button
            onClick={() => {
              if (!editingProductId) resetProductForm();
              setActiveTab('product_form');
            }}
            className={`flex-1 min-w-[96px] py-2.5 text-xs font-bold text-center border-b-2 transition flex items-center justify-center gap-1 ${
              activeTab === 'product_form'
                ? 'border-[#f97316] text-[#f97316] bg-orange-50/40'
                : 'border-transparent text-gray-500 hover:text-gray-900'
            }`}
          >
            <Plus size={14} /> {editingProductId ? 'Edit Item' : 'Add Product'}
          </button>
        )}
        {activeSeller && (
          <button
            onClick={() => setActiveTab('orders')}
            className={`flex-1 min-w-[96px] py-2.5 text-xs font-bold text-center border-b-2 transition ${
              activeTab === 'orders'
                ? 'border-[#1e3a8a] text-[#1e3a8a] bg-blue-50/40'
                : 'border-transparent text-gray-500 hover:text-gray-900'
            }`}
          >
            Orders ({sellerOrders.length})
          </button>
        )}
        {activeSeller && (
          <button
            onClick={() => setActiveTab('payouts_kyc')}
            className={`flex-1 min-w-[100px] py-2.5 text-xs font-bold text-center border-b-2 transition ${
              activeTab === 'payouts_kyc'
                ? 'border-[#1e3a8a] text-[#1e3a8a] bg-blue-50/40'
                : 'border-transparent text-gray-500 hover:text-gray-900'
            }`}
          >
            KYC & Payouts
          </button>
        )}
        {!activeSeller && (
          <button
            onClick={() => setActiveTab('register')}
            className={`flex-1 py-2.5 text-xs font-bold text-center border-b-2 transition ${
              activeTab === 'register'
                ? 'border-[#1e3a8a] text-[#1e3a8a] bg-blue-50/40'
                : 'border-transparent text-gray-500 hover:text-gray-900'
            }`}
          >
            Register Store
          </button>
        )}
      </div>

      {/* Main Body per tab */}
      <div className="p-3">
        {!currentUser && (
          <div className="mb-3 p-4 bg-amber-50 border border-amber-200 rounded-xl text-xs text-amber-900 flex items-center gap-2">
            <AlertCircle size={16} className="shrink-0" />
            <span>Please sign in with your Supabase account to apply as a seller or manage a store.</span>
          </div>
        )}

        {!marketplaceWritesEnabled && (
          <div className="mb-3 p-3 bg-amber-50 border border-amber-200 rounded-xl text-xs text-amber-900 flex items-center gap-2 font-medium">
            <Lock size={15} className="shrink-0" />
            <span>Marketplace writes are currently paused pending security verification. Seller edits and fulfillment are temporarily locked.</span>
          </div>
        )}

        {activeSeller && activeSeller.status !== 'approved' && (
          <div className="mb-3 p-3.5 bg-amber-50 border border-amber-200 rounded-xl text-xs text-amber-900">
            Store status is currently <strong className="capitalize">{activeSeller.status}</strong>. Product publishing and fulfillment actions unlock after admin approval.
          </div>
        )}

        {activeSeller && activeSeller.isArchived && (
          <div className="mb-3 p-3.5 bg-red-50 border border-red-200 rounded-xl text-xs text-red-900 flex items-center gap-2 font-medium">
            <Archive size={15} className="shrink-0" />
            <span>This seller store is archived. Creating, editing, or restoring product listings and uploading product/KYC files are disabled.</span>
          </div>
        )}

        {actionError && (
          <div className="mb-3 p-3 bg-red-50 border border-red-200 text-red-800 text-xs rounded-xl font-bold flex items-start gap-2" role="alert">
            <AlertCircle size={15} className="shrink-0 mt-0.5" />
            <span>{actionError}</span>
          </div>
        )}

        {productSuccessMsg && (
          <div className="mb-3 p-3 bg-emerald-50 border border-emerald-200 text-emerald-800 text-xs rounded-xl font-bold flex items-center gap-2">
            <CheckCircle size={16} className="shrink-0" />
            <span>{productSuccessMsg}</span>
          </div>
        )}

        {/* Tab 1: Product Catalog */}
        {activeTab === 'catalog' && activeSeller && (
          <div className="space-y-3">
            <div className="grid grid-cols-3 gap-2">
              <div className="bg-white p-3 rounded-xl border border-gray-200 shadow-xs">
                <span className="text-[10px] text-gray-500 uppercase font-bold block">Active Gross</span>
                <p className="text-base font-black text-[#1e3a8a]">
                  ₹{activeFinancials.gross.toLocaleString('en-IN')}
                </p>
                <span className="text-[9px] text-gray-500 font-bold">Non-cancelled orders</span>
              </div>
              <div className="bg-white p-3 rounded-xl border border-gray-200 shadow-xs">
                <span className="text-[10px] text-gray-500 uppercase font-bold block">Live Items</span>
                <p className="text-base font-black text-gray-900">{sellerProducts.length}</p>
                <span className="text-[9px] text-blue-600 font-bold">In catalog</span>
              </div>
              <div className="bg-white p-3 rounded-xl border border-gray-200 shadow-xs">
                <span className="text-[10px] text-gray-500 uppercase font-bold block">Commission</span>
                <p className="text-base font-black text-gray-800">{activeSeller.commissionRate}%</p>
                <span className="text-[9px] text-gray-500 font-bold">Platform fee rate</span>
              </div>
            </div>

            <div className="flex items-center justify-between pt-1 gap-2 flex-wrap">
              <h3 className="text-xs font-bold text-gray-800 uppercase tracking-wider truncate max-w-[200px]">
                Inventory • {activeSeller.storeName}
              </h3>
              <div className="flex items-center gap-2">
                <select
                  value={catalogFilter}
                  onChange={(e) => setCatalogFilter(e.target.value as 'active' | 'archived' | 'all')}
                  className="text-[10px] font-bold px-2 py-1 border border-gray-300 rounded-lg bg-white text-gray-700"
                >
                  <option value="active">Active ({sellerProducts.filter((p) => !p.isArchived).length})</option>
                  <option value="archived">Archived ({sellerProducts.filter((p) => p.isArchived).length})</option>
                  <option value="all">All ({sellerProducts.length})</option>
                </select>
                <button
                  disabled={activeSeller.status !== 'approved' || Boolean(activeSeller.isArchived) || !marketplaceWritesEnabled}
                  onClick={() => {
                    resetProductForm();
                    setActiveTab('product_form');
                  }}
                  className="text-xs font-bold text-[#f97316] flex items-center gap-1 hover:underline disabled:opacity-40"
                >
                  <Plus size={13} /> Add New Item
                </button>
              </div>
            </div>

            {visibleSellerProducts.length === 0 ? (
              <div className="text-center py-10 bg-white rounded-xl border border-gray-200 p-4">
                <Package size={32} className="mx-auto text-gray-400 mb-2" />
                <h4 className="font-bold text-gray-800 text-sm">
                  {catalogFilter === 'archived' ? 'No archived products' : 'No products listed yet'}
                </h4>
                <p className="text-xs text-gray-500 mb-3">
                  {activeSeller.status === 'approved'
                    ? 'Add your first product to start receiving Cash on Delivery orders.'
                    : 'Your store is awaiting admin approval before listings can be published.'}
                </p>
                {activeSeller.status === 'approved' && !activeSeller.isArchived && catalogFilter !== 'archived' && (
                  <button
                    disabled={!marketplaceWritesEnabled}
                    onClick={() => {
                      resetProductForm();
                      setActiveTab('product_form');
                    }}
                    className="px-4 py-2 bg-[#f97316] text-white text-xs font-bold rounded-lg shadow disabled:opacity-50"
                  >
                    List a Product
                  </button>
                )}
              </div>
            ) : (
              <div className="space-y-2">
                {visibleSellerProducts.map((prod) => (
                  <div
                    key={prod.id}
                    className={`bg-white p-3 rounded-xl border flex items-center justify-between gap-2.5 shadow-xs ${
                      prod.isArchived ? 'border-gray-200 opacity-75' : 'border-gray-200'
                    }`}
                  >
                    {prod.imageUrl ? (
                      <img
                        src={prod.imageUrl}
                        alt={prod.title}
                        className="w-14 h-14 rounded-lg object-cover bg-gray-50 shrink-0"
                      />
                    ) : (
                      <div className="w-14 h-14 rounded-lg bg-gray-100 flex items-center justify-center text-gray-400 shrink-0">
                        <Package size={20} />
                      </div>
                    )}
                    <div className="flex-1 min-w-0">
                      <div className="flex items-center gap-1.5">
                        <h4 className="text-xs font-bold text-gray-900 truncate">{prod.title}</h4>
                        {prod.isArchived && (
                          <span className="text-[9px] font-bold bg-gray-200 text-gray-700 px-1.5 py-0.2 rounded">
                            Archived
                          </span>
                        )}
                      </div>
                      <p className="text-[10px] text-gray-500 capitalize">
                        {prod.category} {prod.badge ? `• ${prod.badge}` : ''}
                      </p>
                      <div className="flex items-center gap-2 mt-1 flex-wrap">
                        <span className="text-xs font-extrabold text-[#1e3a8a]">
                          ₹{prod.price.toLocaleString('en-IN')}
                        </span>
                        <span className="text-[10px] text-gray-400 line-through">
                          ₹{prod.mrp.toLocaleString('en-IN')}
                        </span>
                        <span
                          className={`text-[10px] font-bold px-1.5 py-0.2 rounded ${
                            prod.stock === 0
                              ? 'text-red-700 bg-red-50'
                              : prod.stock <= 5
                              ? 'text-amber-700 bg-amber-50'
                              : 'text-emerald-700 bg-emerald-50'
                          }`}
                        >
                          Stock: {prod.stock}
                        </span>
                      </div>
                    </div>
                    <div className="flex items-center gap-1 shrink-0">
                      <button
                        disabled={activeSeller.status !== 'approved' || Boolean(activeSeller.isArchived) || !marketplaceWritesEnabled}
                        onClick={() => startEditProduct(prod)}
                        className="text-gray-500 hover:text-[#1e3a8a] p-1.5 rounded-lg hover:bg-blue-50 transition disabled:opacity-40"
                        title={activeSeller.isArchived ? 'Archived stores cannot edit listings' : 'Edit Product'}
                      >
                        <Edit3 size={15} />
                      </button>
                      <button
                        disabled={
                          activeSeller.status !== 'approved' ||
                          Boolean(activeSeller.isArchived) ||
                          (Boolean(prod.isArchived) && Boolean(prod.isArchivedByAdmin)) ||
                          !marketplaceWritesEnabled
                        }
                        onClick={async () => {
                          setActionError('');
                          try {
                            await archiveProduct(prod.id, !prod.isArchived);
                            setProductSuccessMsg(
                              prod.isArchived
                                ? `"${prod.title}" restored to active catalog.`
                                : `"${prod.title}" archived from public buyer catalog.`
                            );
                          } catch (err: any) {
                            setActionError(err?.message || 'Unable to update product archive status.');
                          }
                        }}
                        className="text-gray-500 hover:text-amber-700 p-1.5 rounded-lg hover:bg-amber-50 transition disabled:opacity-40"
                        title={
                          prod.isArchived && prod.isArchivedByAdmin
                            ? 'Archived by Admin (Admin restore required)'
                            : prod.isArchived
                            ? 'Restore Product'
                            : 'Archive Product'
                        }
                      >
                        {prod.isArchived ? <RotateCcw size={15} /> : <Archive size={15} />}
                      </button>
                    </div>
                  </div>
                ))}
              </div>
            )}
          </div>
        )}

        {/* Tab 2: Add / Edit Product */}
        {activeTab === 'product_form' && activeSeller && activeSeller.status === 'approved' && (
          <form
            onSubmit={handleSaveProductSubmit}
            className="bg-white rounded-xl border border-gray-200 p-4 space-y-3.5 shadow-sm"
          >
            <div className="flex justify-between items-center border-b border-gray-100 pb-2">
              <h3 className="text-sm font-bold text-gray-900 flex items-center gap-1.5">
                {editingProductId ? (
                  <>
                    <Edit3 size={16} className="text-[#1e3a8a]" /> Edit Product Listing
                  </>
                ) : (
                  <>
                    <Plus size={16} className="text-[#f97316]" /> Add Product to SARVEX India
                  </>
                )}
              </h3>
              {editingProductId && (
                <button
                  type="button"
                  onClick={() => {
                    resetProductForm();
                    setActiveTab('catalog');
                  }}
                  className="text-[11px] font-bold text-gray-500 hover:text-gray-800"
                >
                  Cancel Edit
                </button>
              )}
            </div>

            <div>
              <label className="text-[11px] font-bold text-gray-700 block mb-1">
                Product Title *
              </label>
              <input
                type="text"
                required
                value={newTitle}
                onChange={(e) => setNewTitle(e.target.value)}
                placeholder="e.g. Handcrafted Cotton Banarasi Saree"
                className="w-full text-xs px-3 py-2 border border-gray-300 rounded-lg focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
              />
            </div>

            <div>
              <label className="text-[11px] font-bold text-gray-700 block mb-1">
                Category *
              </label>
              <select
                value={newCategory}
                onChange={(e) => setNewCategory(e.target.value)}
                className="w-full text-xs px-2.5 py-2 border border-gray-300 rounded-lg bg-white focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none capitalize"
              >
                {categories.map((c) => (
                  <option key={c.id} value={c.slug}>
                    {c.name}
                  </option>
                ))}
              </select>
            </div>

            <div className="grid grid-cols-3 gap-2">
              <div>
                <label className="text-[11px] font-bold text-gray-700 block mb-1">
                  Price (₹) *
                </label>
                <input
                  type="number"
                  required
                  min={1}
                  value={newPrice}
                  onChange={(e) => setNewPrice(e.target.value ? Number(e.target.value) : '')}
                  placeholder="Selling Price"
                  className="w-full text-xs px-2.5 py-2 border border-gray-300 rounded-lg font-mono focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
                />
              </div>

              <div>
                <label className="text-[11px] font-bold text-gray-700 block mb-1">
                  MRP (₹) *
                </label>
                <input
                  type="number"
                  required
                  min={1}
                  value={newMrp}
                  onChange={(e) => setNewMrp(e.target.value ? Number(e.target.value) : '')}
                  placeholder="Original MRP"
                  className="w-full text-xs px-2.5 py-2 border border-gray-300 rounded-lg font-mono focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
                />
              </div>

              <div>
                <label className="text-[11px] font-bold text-gray-700 block mb-1">
                  Stock Qty *
                </label>
                <input
                  type="number"
                  required
                  min={0}
                  value={newStock}
                  onChange={(e) => setNewStock(e.target.value !== '' ? Number(e.target.value) : '')}
                  placeholder="Qty"
                  className="w-full text-xs px-2.5 py-2 border border-gray-300 rounded-lg font-mono focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
                />
              </div>
            </div>

            {/* Product Image Upload + URL */}
            <div className="space-y-2">
              <div className="flex items-center justify-between">
                <label className="text-[11px] font-bold text-gray-700">
                  Product Image (Upload or URL) *
                </label>
                <label
                  className={`inline-flex items-center gap-1 px-2.5 py-1 bg-blue-50 text-[#1e3a8a] border border-blue-200 rounded-lg text-[11px] font-bold ${
                    isUploadingImg || !marketplaceWritesEnabled || activeSeller.isArchived
                      ? 'opacity-50 pointer-events-none'
                      : 'cursor-pointer hover:bg-blue-100'
                  }`}
                >
                  {isUploadingImg ? <Loader2 size={12} className="animate-spin" /> : <Upload size={12} />}
                  <span>
                    {!marketplaceWritesEnabled
                      ? 'Writes Paused'
                      : isUploadingImg
                      ? 'Uploading...'
                      : 'Upload Image'}
                  </span>
                  <input
                    type="file"
                    accept="image/jpeg,image/png,image/webp,image/gif"
                    onChange={handleProductImageUpload}
                    disabled={isUploadingImg || !marketplaceWritesEnabled || Boolean(activeSeller.isArchived)}
                    className="hidden"
                  />
                </label>
              </div>
              <input
                type="url"
                required
                value={newImageUrl}
                onChange={(e) => setNewImageUrl(e.target.value)}
                placeholder="https://... (auto-filled after upload)"
                className="w-full text-xs px-3 py-2 border border-gray-300 rounded-lg focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
              />
              {newImageUrl.trim() && (
                <div className="flex items-center gap-2 p-2 bg-gray-50 rounded-lg border border-gray-200">
                  <img
                    src={newImageUrl.trim()}
                    alt="Preview"
                    className="w-12 h-12 rounded object-cover bg-white border border-gray-200"
                  />
                  <span className="text-[10px] text-gray-600 truncate">Image preview ready</span>
                </div>
              )}
            </div>

            <div>
              <label className="text-[11px] font-bold text-gray-700 block mb-1">
                Product Description
              </label>
              <textarea
                rows={3}
                value={newDesc}
                onChange={(e) => setNewDesc(e.target.value)}
                placeholder="Key features, material, dimensions, or care instructions..."
                className="w-full text-xs px-3 py-2 border border-gray-300 rounded-lg focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
              />
            </div>

            {activeSeller.isArchived && (
              <div className="p-2.5 bg-red-50 border border-red-200 text-red-700 rounded-lg text-xs font-semibold">
                This store is archived. Creating or updating product listings is disabled.
              </div>
            )}

            <button
              type="submit"
              disabled={isSavingProduct || isUploadingImg || !marketplaceWritesEnabled || Boolean(activeSeller.isArchived)}
              className="w-full py-3 bg-[#1e3a8a] hover:bg-blue-800 disabled:opacity-50 text-white font-bold text-xs rounded-xl shadow transition tap-effect"
            >
              {!marketplaceWritesEnabled
                ? 'Marketplace Writes Paused'
                : isSavingProduct
                ? 'Saving Product...'
                : editingProductId
                ? 'Save Product Changes'
                : 'Publish Product to Marketplace'}
            </button>
          </form>
        )}

        {/* Tab 3: Order Fulfillment (V4.1 per-item strict RPC chain placed->confirmed->packed->shipped) */}
        {activeTab === 'orders' && activeSeller && (
          <div className="space-y-3">
            <h3 className="text-xs font-bold text-gray-800 uppercase tracking-wider">
              Orders Containing Your Items ({sellerOrders.length})
            </h3>

            {sellerOrders.length === 0 ? (
              <div className="text-center py-10 bg-white rounded-xl border border-gray-200 p-4">
                <Truck size={32} className="mx-auto text-gray-400 mb-2" />
                <h4 className="font-bold text-gray-800 text-sm">No orders yet</h4>
                <p className="text-xs text-gray-500">Customer orders containing your listings appear here.</p>
              </div>
            ) : (
              <div className="space-y-3">
                {sellerOrders.map((order) => {
                  const itemsForThisSeller = order.items.filter(
                    (i) => i.sellerId === activeSeller.id
                  );
                  const activeItems = itemsForThisSeller.filter((i) => i.itemStatus !== 'cancelled');
                  const orderGross = activeItems.reduce((s, i) => s + i.price * i.quantity, 0);
                  const orderNet = activeItems.reduce((s, i) => {
                    const itemGross = i.price * i.quantity;
                    const rate = i.commissionRate ?? activeSeller.commissionRate;
                    const netVal =
                      i.sellerPayableAmount ?? Number((itemGross - (itemGross * rate) / 100).toFixed(2));
                    return s + netVal;
                  }, 0);
                  const isQuarantined =
                    order.financialReconciliationStatus === 'quarantined_legacy_mismatch';

                  return (
                    <div
                      key={order.id}
                      className="bg-white rounded-xl border border-gray-200 p-3.5 space-y-2 shadow-xs"
                    >
                      <div className="flex justify-between items-start gap-2">
                        <div>
                          <div className="flex items-center gap-2 flex-wrap">
                            <span className="font-mono font-bold text-xs text-[#1e3a8a]">
                              #{order.id}
                            </span>
                            <span
                              className={`text-[10px] font-bold px-2 py-0.5 rounded-full capitalize ${
                                order.status === 'cancelled'
                                  ? 'bg-red-50 text-red-700'
                                  : order.status === 'delivered'
                                  ? 'bg-emerald-50 text-emerald-700'
                                  : 'bg-blue-50 text-blue-800'
                              }`}
                            >
                              {order.status.replace(/_/g, ' ')}
                            </span>
                            {isQuarantined && (
                              <span className="text-[10px] font-bold px-2 py-0.5 rounded-full bg-red-100 text-red-800">
                                Quarantined
                              </span>
                            )}
                          </div>
                          <p className="text-[10px] text-gray-600 mt-0.5">
                            {order.customerName} • {order.city}, {order.state} ({order.pincode})
                          </p>
                        </div>
                        <div className="text-right shrink-0">
                          <span className="text-xs font-black text-gray-900 block">
                            Active COD: ₹{orderGross.toLocaleString('en-IN')}
                          </span>
                          <span className="text-[10px] text-emerald-700 font-bold">
                            Net: ₹{orderNet.toLocaleString('en-IN')}
                          </span>
                        </div>
                      </div>

                      {isQuarantined && (
                        <div className="p-2 bg-red-50 border border-red-200 rounded-lg text-[10px] text-red-800 font-semibold">
                          Quarantined legacy mismatch: Fulfillment and cancellation are blocked pending DBA reconciliation.
                        </div>
                      )}

                      <div className="border-t border-gray-100 pt-2 space-y-2">
                        {itemsForThisSeller.map((it) => {
                          const st = it.itemStatus || order.status || 'placed';
                          const isBusy = busyOrderId === it.id;
                          const canMutate =
                            !isQuarantined &&
                            marketplaceWritesEnabled &&
                            activeSeller.status === 'approved';
                          return (
                            <div
                              key={it.id}
                              className="p-2 bg-gray-50/70 rounded-lg border border-gray-100 space-y-1.5"
                            >
                              <div className="text-xs text-gray-700 flex justify-between items-center gap-2">
                                <div className="min-w-0">
                                  <span className="truncate font-semibold block max-w-[210px]">
                                    {it.quantity}x {it.title}
                                  </span>
                                  <span
                                    className={`inline-block mt-0.5 text-[9px] font-bold px-1.5 py-0.2 rounded-full capitalize ${
                                      st === 'cancelled'
                                        ? 'bg-red-100 text-red-700'
                                        : st === 'delivered'
                                        ? 'bg-emerald-100 text-emerald-800'
                                        : 'bg-blue-100 text-blue-800'
                                    }`}
                                  >
                                    {st.replace(/_/g, ' ')}
                                  </span>
                                </div>
                                <span
                                  className={`font-semibold shrink-0 ${
                                    st === 'cancelled' ? 'line-through text-gray-400' : ''
                                  }`}
                                >
                                  ₹{(it.price * it.quantity).toLocaleString('en-IN')}
                                </span>
                              </div>

                              <div className="flex gap-1.5 flex-wrap justify-end">
                                {st === 'placed' && (
                                  <button
                                    disabled={isBusy || !canMutate}
                                    onClick={() => void handleItemStep([it.id], 'confirmed', it.id)}
                                    className="px-2.5 py-1 bg-blue-100 text-[#1e3a8a] text-[10px] font-bold rounded hover:bg-blue-200 disabled:opacity-50"
                                  >
                                    {isBusy ? 'Updating...' : 'Confirm Item'}
                                  </button>
                                )}
                                {st === 'confirmed' && (
                                  <button
                                    disabled={isBusy || !canMutate}
                                    onClick={() => void handleItemStep([it.id], 'packed', it.id)}
                                    className="px-2.5 py-1 bg-indigo-100 text-indigo-800 text-[10px] font-bold rounded hover:bg-indigo-200 disabled:opacity-50"
                                  >
                                    {isBusy ? 'Updating...' : 'Mark Packed'}
                                  </button>
                                )}
                                {st === 'packed' && (
                                  <button
                                    disabled={isBusy || !canMutate}
                                    onClick={() => void handleItemStep([it.id], 'shipped', it.id)}
                                    className="px-2.5 py-1 bg-[#1e3a8a] text-white text-[10px] font-bold rounded hover:bg-blue-800 disabled:opacity-50"
                                  >
                                    {isBusy ? 'Updating...' : 'Hand to Courier (Ship)'}
                                  </button>
                                )}
                                {(st === 'placed' || st === 'confirmed') && (
                                  <button
                                    disabled={isBusy || !canMutate}
                                    onClick={() => void handleSellerCancelItem(it.id)}
                                    className="px-2.5 py-1 bg-red-50 text-red-700 border border-red-200 text-[10px] font-bold rounded hover:bg-red-100 disabled:opacity-50"
                                  >
                                    Cancel & Restock
                                  </button>
                                )}
                                {(st === 'shipped' || st === 'out_for_delivery') && (
                                  <span className="text-[10px] text-blue-700 font-bold">
                                    In Logistics Transit
                                  </span>
                                )}
                                {st === 'delivered' && (
                                  <span className="text-[10px] text-emerald-700 font-bold">
                                    Delivered ✓
                                  </span>
                                )}
                                {st === 'cancelled' && (
                                  <span className="text-[10px] text-red-600 font-bold">
                                    Cancelled (Restocked)
                                  </span>
                                )}
                              </div>
                            </div>
                          );
                        })}
                      </div>
                    </div>
                  );
                })}
              </div>
            )}
          </div>
        )}

        {/* Tab 4: Earnings, Payouts & KYC Documents */}
        {activeTab === 'payouts_kyc' && activeSeller && (
          <div className="space-y-3">
            {/* Real Financial Ledger Summary */}
            <div className="bg-white rounded-xl border border-gray-200 p-4 space-y-3 shadow-xs">
              <div className="flex items-center justify-between">
                <h3 className="text-xs font-bold text-gray-900 uppercase tracking-wider flex items-center gap-1.5">
                  <Wallet size={15} className="text-[#1e3a8a]" /> Earnings & Commission Ledger
                </h3>
                <span className="text-[10px] font-bold bg-blue-50 text-[#1e3a8a] px-2 py-0.5 rounded">
                  Rate: {activeSeller.commissionRate}%
                </span>
              </div>

              <div className="grid grid-cols-3 gap-2">
                <div className="p-2.5 bg-gray-50 rounded-lg border border-gray-100">
                  <span className="text-[10px] text-gray-500 block font-semibold">Delivered Gross</span>
                  <span className="text-sm font-black text-gray-900">
                    ₹{deliveredFinancials.gross.toLocaleString('en-IN')}
                  </span>
                </div>
                <div className="p-2.5 bg-gray-50 rounded-lg border border-gray-100">
                  <span className="text-[10px] text-gray-500 block font-semibold">Platform Fee</span>
                  <span className="text-sm font-black text-amber-700">
                    -₹{deliveredFinancials.commission.toLocaleString('en-IN')}
                  </span>
                </div>
                <div className="p-2.5 bg-emerald-50 rounded-lg border border-emerald-100">
                  <span className="text-[10px] text-emerald-800 block font-semibold">Net Payable</span>
                  <span className="text-sm font-black text-emerald-700">
                    ₹{deliveredFinancials.net.toLocaleString('en-IN')}
                  </span>
                </div>
              </div>

              <div className="flex items-center justify-between text-xs pt-1 border-t border-gray-100">
                <span className="text-gray-600">Total Settled Payouts:</span>
                <span className="font-extrabold text-[#1e3a8a]">
                  ₹{totalSettledPayouts.toLocaleString('en-IN')}
                </span>
              </div>

              {/* Settlement Records */}
              <div className="space-y-1.5 pt-2 border-t border-gray-100">
                <h4 className="text-[11px] font-bold text-gray-700">Payout Settlement History</h4>
                {myPayouts.length === 0 ? (
                  <p className="text-xs text-gray-500 py-2">
                    No payouts recorded yet. Settlements are posted by Central Admin after order delivery.
                  </p>
                ) : (
                  myPayouts.map((payout) => (
                    <div
                      key={payout.id}
                      className="flex items-center justify-between p-2.5 bg-gray-50 rounded-lg border border-gray-200 text-xs"
                    >
                      <div>
                        <p className="font-bold text-gray-900">
                          Net ₹{payout.netPayable.toLocaleString('en-IN')}
                        </p>
                        <p className="text-[10px] text-gray-500">
                          Gross ₹{payout.grossAmount.toLocaleString('en-IN')} • Fee ₹{payout.commissionAmount.toLocaleString('en-IN')}
                        </p>
                        {payout.referenceNote && (
                          <p className="text-[10px] text-gray-600 font-mono">{payout.referenceNote}</p>
                        )}
                      </div>
                      <div className="text-right">
                        <span
                          className={`text-[10px] font-bold px-2 py-0.5 rounded-full capitalize ${
                            payout.payoutStatus === 'settled'
                              ? 'bg-emerald-100 text-emerald-800'
                              : payout.payoutStatus === 'failed'
                              ? 'bg-red-100 text-red-700'
                              : 'bg-amber-100 text-amber-800'
                          }`}
                        >
                          {payout.payoutStatus}
                        </span>
                        <p className="text-[9px] text-gray-400 mt-1">
                          {new Date(payout.settledAt || payout.createdAt).toLocaleDateString('en-IN')}
                        </p>
                      </div>
                    </div>
                  ))
                )}
              </div>
            </div>

            {/* KYC Document & Payout Details */}
            <div className="bg-white rounded-xl border border-gray-200 p-4 space-y-3 shadow-xs">
              <h3 className="text-xs font-bold text-gray-900 uppercase tracking-wider flex items-center gap-1.5">
                <FileText size={15} className="text-[#f97316]" /> KYC & Settlement Details
              </h3>

              <div className="text-xs space-y-1 bg-gray-50 p-3 rounded-lg border border-gray-100">
                <p>
                  <span className="text-gray-500">UPI ID:</span>{' '}
                  <strong className="font-mono">{activeSeller.upiId || 'Not provided'}</strong>
                </p>
                <p>
                  <span className="text-gray-500">Bank Account:</span>{' '}
                  <strong className="font-mono">{activeSeller.bankAccount || 'Not provided'}</strong>
                </p>
                <p>
                  <span className="text-gray-500">IFSC:</span>{' '}
                  <strong className="font-mono">{activeSeller.ifscCode || 'Not provided'}</strong>
                </p>
              </div>

              <div className="space-y-2">
                <div className="flex items-center justify-between">
                  <span className="text-xs font-bold text-gray-800">
                    KYC Document (GST / PAN / Shop Proof)
                  </span>
                  <span className="text-[10px] font-semibold text-gray-500">
                    {activeSeller.kycDocumentPath ? 'Uploaded (Private Bucket)' : 'Missing'}
                  </span>
                </div>

                {activeSeller.kycDocumentPath && (
                  <button
                    type="button"
                    onClick={handlePreviewKyc}
                    disabled={loadingKycPreview}
                    className="w-full py-2 bg-blue-50 hover:bg-blue-100 text-[#1e3a8a] text-xs font-bold rounded-lg border border-blue-200 flex items-center justify-center gap-1.5"
                  >
                    {loadingKycPreview ? <Loader2 size={14} className="animate-spin" /> : <Eye size={14} />}
                    <span>{loadingKycPreview ? 'Generating Temporary Link...' : 'Preview Uploaded KYC Document'}</span>
                  </button>
                )}

                {activeSeller.status === 'approved' || activeSeller.status === 'suspended' || activeSeller.isArchived ? (
                  <p className="text-[11px] text-gray-500">
                    {activeSeller.isArchived
                      ? 'KYC document uploads are disabled for archived seller stores.'
                      : 'KYC documents are locked after store approval. Contact Central Admin for re-verification.'}
                  </p>
                ) : (
                  <label
                    className={`w-full py-2.5 px-3 bg-orange-50 text-[#ea580c] border border-orange-200 rounded-lg text-xs font-bold flex items-center justify-center gap-1.5 ${
                      isUploadingKyc || !marketplaceWritesEnabled
                        ? 'opacity-50 pointer-events-none'
                        : 'hover:bg-orange-100 cursor-pointer'
                    }`}
                  >
                    {isUploadingKyc ? <Loader2 size={14} className="animate-spin" /> : <Upload size={14} />}
                    <span>
                      {!marketplaceWritesEnabled
                        ? 'KYC Uploads Paused (Write Freeze Active)'
                        : isUploadingKyc
                        ? 'Uploading Encrypted KYC File...'
                        : activeSeller.kycDocumentPath
                        ? 'Replace KYC Document (PDF/JPG/PNG, max 10 MB)'
                        : 'Upload KYC Document (PDF/JPG/PNG, max 10 MB)'}
                    </span>
                    <input
                      type="file"
                      accept="application/pdf,image/jpeg,image/png,image/webp"
                      onChange={handleExistingKycUpload}
                      disabled={isUploadingKyc || !marketplaceWritesEnabled}
                      className="hidden"
                    />
                  </label>
                )}
              </div>
            </div>
          </div>
        )}

        {/* Tab 5: Register as Seller */}
        {activeTab === 'register' && !activeSeller && currentUser && (
          <form
            onSubmit={handleRegisterSubmit}
            className="bg-white rounded-xl border border-gray-200 p-4 space-y-3.5 shadow-sm"
          >
            <div className="border-b border-gray-100 pb-2">
              <h3 className="text-sm font-bold text-gray-900 flex items-center gap-1.5">
                <Store size={16} className="text-[#f97316]" /> Register New Seller Store
              </h3>
              <p className="text-xs text-gray-500 mt-0.5">
                Submit your business details and KYC document for admin review. Product listing unlocks once approved.
              </p>
            </div>

            <div>
              <label className="text-[11px] font-bold text-gray-700 block mb-1">
                Store Name *
              </label>
              <input
                type="text"
                required
                value={storeName}
                onChange={(e) => setStoreName(e.target.value)}
                placeholder="e.g. Royal Handlooms Varanasi"
                className="w-full text-xs px-3 py-2 border border-gray-300 rounded-lg focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
              />
            </div>

            <div>
              <label className="text-[11px] font-bold text-gray-700 block mb-1">
                Owner / Authorized Person Name *
              </label>
              <input
                type="text"
                required
                value={ownerName}
                onChange={(e) => setOwnerName(e.target.value)}
                placeholder="Owner full name"
                className="w-full text-xs px-3 py-2 border border-gray-300 rounded-lg focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
              />
            </div>

            <div className="grid grid-cols-2 gap-2">
              <div>
                <label className="text-[11px] font-bold text-gray-700 block mb-1">Account Email *</label>
                <input
                  type="email"
                  required
                  value={sellerEmail}
                  onChange={(e) => setSellerEmail(e.target.value)}
                  placeholder="you@example.com"
                  className="w-full text-xs px-3 py-2 border border-gray-300 rounded-lg focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
                />
              </div>

              <div>
                <label className="text-[11px] font-bold text-gray-700 block mb-1">
                  Contact Phone *
                </label>
                <input
                  type="tel"
                  required
                  maxLength={10}
                  pattern="[0-9]{10}"
                  value={sellerPhone}
                  onChange={(e) => setSellerPhone(e.target.value.replace(/\D/g, ''))}
                  placeholder="10-digit mobile"
                  className="w-full text-xs px-3 py-2 border border-gray-300 rounded-lg font-mono focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
                />
              </div>
            </div>

            <div className="grid grid-cols-3 gap-2">
              <div>
                <label className="text-[11px] font-bold text-gray-700 block mb-1">City *</label>
                <input
                  type="text"
                  required
                  value={sellerCity}
                  onChange={(e) => setSellerCity(e.target.value)}
                  placeholder="Jaipur"
                  className="w-full text-xs px-2.5 py-2 border border-gray-300 rounded-lg focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
                />
              </div>

              <div>
                <label className="text-[11px] font-bold text-gray-700 block mb-1">State *</label>
                <select
                  required
                  value={sellerState}
                  onChange={(e) => setSellerState(e.target.value)}
                  className="w-full text-xs px-2 py-2 border border-gray-300 rounded-lg bg-white focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
                >
                  {INDIAN_STATES.map((st) => (
                    <option key={st} value={st}>
                      {st}
                    </option>
                  ))}
                </select>
              </div>

              <div>
                <label className="text-[11px] font-bold text-gray-700 block mb-1">Pincode *</label>
                <input
                  type="text"
                  maxLength={6}
                  required
                  pattern="[1-9][0-9]{5}"
                  value={sellerPincode}
                  onChange={(e) => setSellerPincode(e.target.value.replace(/\D/g, ''))}
                  placeholder="302001"
                  className="w-full text-xs px-2.5 py-2 border border-gray-300 rounded-lg font-mono focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
                />
              </div>
            </div>

            <div>
              <label className="text-[11px] font-bold text-gray-700 block mb-1">
                Warehouse / Pickup Address *
              </label>
              <textarea
                required
                rows={2}
                value={pickupAddress}
                onChange={(e) => setPickupAddress(e.target.value)}
                placeholder="Complete pickup address for courier dispatch"
                className="w-full text-xs px-3 py-2 border border-gray-300 rounded-lg focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
              />
            </div>

            <div className="grid grid-cols-3 gap-2">
              <div>
                <label className="text-[11px] font-bold text-gray-700 block mb-1">UPI ID</label>
                <input
                  type="text"
                  value={upiId}
                  onChange={(e) => setUpiId(e.target.value)}
                  placeholder="shop@upi"
                  className="w-full text-xs px-2.5 py-2 border border-gray-300 rounded-lg font-mono focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
                />
              </div>
              <div>
                <label className="text-[11px] font-bold text-gray-700 block mb-1">Bank Account</label>
                <input
                  type="text"
                  value={bankAccount}
                  onChange={(e) => setBankAccount(e.target.value)}
                  placeholder="Account no."
                  className="w-full text-xs px-2.5 py-2 border border-gray-300 rounded-lg font-mono focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
                />
              </div>
              <div>
                <label className="text-[11px] font-bold text-gray-700 block mb-1">IFSC Code</label>
                <input
                  type="text"
                  value={ifscCode}
                  onChange={(e) => setIfscCode(e.target.value.toUpperCase())}
                  placeholder="SBIN0001234"
                  className="w-full text-xs px-2.5 py-2 border border-gray-300 rounded-lg font-mono focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
                />
              </div>
            </div>

            <div>
              <label className="text-[11px] font-bold text-gray-700 block mb-1">
                KYC Document (Optional at registration — PDF/JPG/PNG, max 10 MB)
              </label>
              <input
                type="file"
                accept="application/pdf,image/jpeg,image/png,image/webp"
                disabled={isSubmittingReg || !marketplaceWritesEnabled}
                onChange={(e) => setRegKycFile(e.target.files?.[0] || null)}
                className="w-full text-xs text-gray-600 file:mr-3 file:py-1.5 file:px-3 file:rounded-lg file:border-0 file:text-xs file:font-bold file:bg-blue-50 file:text-[#1e3a8a] hover:file:bg-blue-100 disabled:opacity-50 disabled:cursor-not-allowed"
              />
            </div>

            <button
              type="submit"
              disabled={isSubmittingReg || !marketplaceWritesEnabled}
              className="w-full py-3 bg-[#f97316] hover:bg-orange-600 disabled:opacity-50 text-white font-extrabold text-xs rounded-xl shadow-md transition tap-effect"
            >
              {!marketplaceWritesEnabled
                ? 'Seller Registration Paused (Write Freeze Active)'
                : isSubmittingReg
                ? 'Submitting Application...'
                : 'Submit Seller Application'}
            </button>
          </form>
        )}
      </div>

      {/* Inline KYC Signed URL Preview Modal (no window.open) */}
      {kycPreviewUrl && (
        <div className="fixed inset-0 z-50 bg-black/70 flex items-center justify-center p-4">
          <div className="bg-white rounded-2xl w-full max-w-md overflow-hidden shadow-2xl">
            <div className="px-4 py-3 bg-[#1e3a8a] text-white flex items-center justify-between">
              <span className="text-xs font-bold">Private KYC Document Preview (5m link)</span>
              <button
                onClick={() => setKycPreviewUrl(null)}
                className="p-1 hover:bg-blue-800 rounded-full"
                aria-label="Close KYC Preview"
              >
                <X size={16} />
              </button>
            </div>
            <div className="p-3 space-y-3">
              <iframe
                src={kycPreviewUrl}
                title="Seller KYC Document"
                className="w-full h-80 border border-gray-200 rounded-lg bg-gray-50"
              />
              <div className="flex items-center justify-between text-xs">
                <a
                  href={kycPreviewUrl}
                  target="_blank"
                  rel="noopener noreferrer"
                  className="text-[#1e3a8a] font-bold underline"
                >
                  Open in Document Viewer
                </a>
                <button
                  onClick={() => setKycPreviewUrl(null)}
                  className="px-3 py-1.5 bg-gray-100 text-gray-800 font-bold rounded-lg"
                >
                  Close
                </button>
              </div>
            </div>
          </div>
        </div>
      )}
    </div>
  );
};
