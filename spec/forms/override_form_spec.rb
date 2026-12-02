describe OverrideForm do
  it 'preserves override reasons as an array' do
    override = described_class.new(override_reasons: ['other'])

    expect(override.override_reasons).to eq(['other'])
  end

  it 'rehydrates override reasons stored as a JSON array string' do
    override = described_class.new(override_reasons: '["other"]')

    expect(override.override_reasons).to eq(['other'])
  end

  it 'a reason for overriding must be given' do
    override = described_class.new(override_reasons: nil)
    expect(override).not_to be_valid
    expect(override.errors[:override_reasons]).to match_array(['Select at least one reason'])
  end

  it 'more details must be given when overriding due to another reason' do
    override = described_class.new(override_reasons: ['other'])
    expect(override).not_to be_valid
    expect(override.errors[:more_detail]).to match_array(['Enter other reason'])
  end

  it 'other reason details can be a maximum of 175 characters long' do
    too_long_reason = 'a' * 176
    override = described_class.new(override_reasons: ['other'], more_detail: too_long_reason)
    expect(override).not_to be_valid
    expect(override.errors[:more_detail]).to match_array(['This reason cannot be more than 175 characters'])
  end

  it 'more details must be given when overriding due to suitability' do
    override = described_class.new(override_reasons: ['suitability'])
    expect(override).not_to be_valid
    expect(override.errors[:suitability_detail]).to match_array(['Enter reason they are not suitable for the recommended POM'])
  end

  it 'suitability details can be a maximum of 175 characters long' do
    too_long_reason = 'a' * 176
    override = described_class.new(override_reasons: ['suitability'], suitability_detail: too_long_reason)
    expect(override).not_to be_valid
    expect(override.errors[:suitability_detail]).to match_array(['This reason cannot be more than 175 characters'])
  end

  it 'accepts details of exactly 175 characters for both selected reasons' do
    override = described_class.new(override_reasons: ['other', 'suitability'], more_detail: 'a' * 175, suitability_detail: 'b' * 175)
    expect(override).to be_valid
  end

  it 'does not validate details for unselected reasons' do
    override = described_class.new(override_reasons: ['continuity'], more_detail: 'a' * 176, suitability_detail: 'b' * 176)
    expect(override).to be_valid
  end

  it 'any other override reason but suitability and other is fine and requires no extra details' do
    override = described_class.new(override_reasons: ['dogs'])
    expect(override).to be_valid
  end
end
